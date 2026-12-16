package __PACKAGE__

import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.content.pm.PackageManager
import java.security.MessageDigest
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.os.Handler
import android.os.Looper
import android.app.PictureInPictureParams
import android.util.Rational
import android.view.WindowManager
import android.os.Bundle
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant

/**
 * SDM's activity.
 *
 * The Flutter engine (and with it the Dart download engine) is created once,
 * cached, and NOT destroyed when this activity closes. Together with
 * [DownloadService] (a foreground service) this keeps downloads running when the
 * app is in the background or has been swiped away.
 */
class SdmFileProvider : androidx.core.content.FileProvider()

/** Opens [path] with another app. Returns "ok", "noApp", "needInstallPermission", "missing" or "error". */
fun openFileNative(ctx: Context, path: String?, mime: String?): String {
    try {
        if (path == null) return "missing"
        val f = java.io.File(path)
        if (!f.exists()) return "missing"
        val isApk = mime == "application/vnd.android.package-archive"
        if (isApk && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !ctx.packageManager.canRequestPackageInstalls()) {
            val s = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                android.net.Uri.parse("package:" + ctx.packageName))
            s.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            ctx.startActivity(s)
            return "needInstallPermission"
        }
        val uri = androidx.core.content.FileProvider.getUriForFile(
            ctx, ctx.packageName + ".sdmfiles", f)
        val i = Intent(Intent.ACTION_VIEW)
        i.setDataAndType(uri, mime ?: "*/*")
        i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        ctx.startActivity(i)
        return "ok"
    } catch (e: android.content.ActivityNotFoundException) {
        return "noApp"
    } catch (e: Exception) {
        return "error"
    }
}

class MainActivity : FlutterActivity() {

    companion object {
        const val ENGINE_ID = "drom_engine"
        const val EXTRA_OPEN = "drom_open"

        private var shareChannel: MethodChannel? = null
        private var notifyChannel: MethodChannel? = null
        private var playerChannel: MethodChannel? = null

        @Volatile
        var current: MainActivity? = null

        @Volatile
        private var pending: String? = null

        @Volatile
        private var pendingOpen: String? = null
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        current = this
        val existed = FlutterEngineCache.getInstance().contains(ENGINE_ID)
        if (!existed) createEngine()
        super.onCreate(savedInstanceState)

        // A link shared into the app, or a tapped "download finished" notification,
        // while the Dart side is already running (engine survived) is pushed right
        // away; on a cold start Dart asks for it.
        if (savedInstanceState == null) {
            val text = sharedText(intent)
            if (text != null) {
                if (existed) shareChannel?.invokeMethod("onShared", text) else pending = text
            }
            val open = openKey(intent)
            if (open != null) {
                if (existed) shareChannel?.invokeMethod("onOpen", open) else pendingOpen = open
            }
        }
    }

    override fun onDestroy() {
        if (current === this) current = null
        super.onDestroy()
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: android.content.res.Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        playerChannel?.invokeMethod("pip", isInPictureInPictureMode)
    }

    override fun getCachedEngineId(): String = ENGINE_ID

    // Keep the engine alive after the activity is gone.
    override fun shouldDestroyEngineWithHost(): Boolean = false

    // Plugins and channels are registered once in createEngine().
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {}

    private fun saveShot(ctx: Context, bmp: Bitmap): Boolean {
        val name = "SDM_" + System.currentTimeMillis() + ".jpg"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val v = android.content.ContentValues()
            v.put(android.provider.MediaStore.Images.Media.DISPLAY_NAME, name)
            v.put(android.provider.MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            v.put(android.provider.MediaStore.Images.Media.RELATIVE_PATH, "Pictures/SDM")
            val uri = ctx.contentResolver.insert(
                android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI, v) ?: return false
            ctx.contentResolver.openOutputStream(uri)?.use {
                bmp.compress(Bitmap.CompressFormat.JPEG, 95, it)
            }
            return true
        }
        val dir = java.io.File(android.os.Environment.getExternalStoragePublicDirectory(
            android.os.Environment.DIRECTORY_PICTURES), "SDM")
        dir.mkdirs()
        val f = java.io.File(dir, name)
        java.io.FileOutputStream(f).use { bmp.compress(Bitmap.CompressFormat.JPEG, 95, it) }
        android.media.MediaScannerConnection.scanFile(ctx, arrayOf(f.absolutePath), null, null)
        return true
    }

    private fun createEngine() {
        val ctx = applicationContext
        val engine = FlutterEngine(ctx)
        GeneratedPluginRegistrant.registerWith(engine)
        setupChannels(ctx, engine)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
    }

    private fun setupChannels(ctx: Context, engine: FlutterEngine) {
        val messenger = engine.dartExecutor.binaryMessenger

        // Links shared from other apps ("Share" -> SDM) and notification taps.
        val share = MethodChannel(messenger, "drom/share")
        share.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialText" -> {
                    result.success(pending)
                    pending = null
                }
                "getInitialOpen" -> {
                    result.success(pendingOpen)
                    pendingOpen = null
                }
                else -> result.notImplemented()
            }
        }
        shareChannel = share

        // Wi-Fi only: is the active network Wi-Fi / Ethernet?
        MethodChannel(messenger, "drom/net").setMethodCallHandler { call, result ->
            if (call.method == "isWifi") result.success(onUnmeteredLink(ctx))
            else result.notImplemented()
        }

        // "Share app": path of the installed APK so Dart can share the file itself.
        MethodChannel(messenger, "drom/app").setMethodCallHandler { call, result ->
            when (call.method) {
                "apkPath" -> result.success(ctx.packageCodePath)
                "openUrl" -> {
                    // tel:, mailto:, whatsapp:, market:, intent:// ... from a web page
                    val u = call.argument<String>("url") ?: ""
                    try {
                        val it = if (u.startsWith("intent:"))
                            Intent.parseUri(u, Intent.URI_INTENT_SCHEME)
                        else Intent(Intent.ACTION_VIEW, android.net.Uri.parse(u))
                        it.addCategory(Intent.CATEGORY_BROWSABLE)
                        it.component = null
                        it.selector = null
                        it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        ctx.startActivity(it)
                        result.success("ok")
                    } catch (e: android.content.ActivityNotFoundException) {
                        val fb = try {
                            if (u.startsWith("intent:"))
                                Intent.parseUri(u, Intent.URI_INTENT_SCHEME)
                                    .getStringExtra("browser_fallback_url")
                            else null
                        } catch (_: Exception) { null }
                        result.success(if (fb != null) "fallback:$fb" else "noApp")
                    } catch (e: Exception) {
                        result.success("error")
                    }
                }
                "battery" -> {
                    try {
                        val i = ctx.registerReceiver(null,
                            IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                        val level = i?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
                        val scale = i?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
                        val st = i?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
                        val charging = st == BatteryManager.BATTERY_STATUS_CHARGING ||
                            st == BatteryManager.BATTERY_STATUS_FULL
                        val pct = if (level >= 0 && scale > 0) level * 100 / scale else -1
                        result.success(mapOf("level" to pct, "charging" to charging))
                    } catch (e: Exception) {
                        result.success(mapOf("level" to -1, "charging" to false))
                    }
                }
                "openFile" -> result.success(
                    openFileNative(ctx, call.argument<String>("path"), call.argument<String>("mime")))
                // is this APK signed like the installed app? ("ok", "signature", "package", "invalid")
                "apkCompat" -> result.success(apkCompat(ctx, call.argument<String>("path")))
                else -> result.notImplemented()
            }
        }

        // Unpacks .7z and .rar files (zip is done in Dart).
        MethodChannel(messenger, "drom/archive").setMethodCallHandler { call, result ->
            if (call.method == "subtracks") {
                // subtitles stored inside the video file (mp4 tx3g, mkv srt / ass)
                val src = call.argument<String>("path") ?: ""
                Thread {
                    val out = ArrayList<HashMap<String, Any>>()
                    try {
                        val probe = android.media.MediaExtractor()
                        probe.setDataSource(src)
                        val infos = ArrayList<Triple<Int, String, String>>()
                        for (i in 0 until probe.trackCount) {
                            val f = probe.getTrackFormat(i)
                            val m = f.getString(android.media.MediaFormat.KEY_MIME) ?: ""
                            if (m.startsWith("text/") || m == "application/x-subrip") {
                                val lang = if (f.containsKey(android.media.MediaFormat.KEY_LANGUAGE))
                                    (f.getString(android.media.MediaFormat.KEY_LANGUAGE) ?: "") else ""
                                infos.add(Triple(i, m, lang))
                            }
                        }
                        probe.release()
                        var k = 0
                        for ((idx, mime, lang) in infos) {
                            if (k >= 6) break
                            val ex = android.media.MediaExtractor()
                            try {
                                ex.setDataSource(src)
                                ex.selectTrack(idx)
                                val buf = java.nio.ByteBuffer.allocate(1 shl 16)
                                val times = ArrayList<Long>()
                                val texts = ArrayList<String>()
                                while (true) {
                                    buf.clear()
                                    val sz = ex.readSampleData(buf, 0)
                                    if (sz < 0) break
                                    val t = ex.sampleTime / 1000
                                    val bytes = ByteArray(sz)
                                    buf.rewind()
                                    buf.get(bytes, 0, sz)
                                    var text = ""
                                    if (mime == "text/3gpp-tt") {
                                        if (sz >= 2) {
                                            val len = ((bytes[0].toInt() and 0xff) shl 8) or (bytes[1].toInt() and 0xff)
                                            if (len > 0 && 2 + len <= sz) text = String(bytes, 2, len, Charsets.UTF_8)
                                        }
                                    } else if (mime == "text/x-ssa") {
                                        val s = String(bytes, Charsets.UTF_8)
                                        var c = 0
                                        var p = 0
                                        while (c < 8 && p >= 0) {
                                            p = s.indexOf(',', p)
                                            if (p >= 0) { p++; c++ }
                                        }
                                        text = if (p >= 0 && c == 8) s.substring(p) else s
                                    } else {
                                        text = String(bytes, Charsets.UTF_8)
                                    }
                                    times.add(t)
                                    texts.add(text)
                                    if (times.size > 20000) break
                                    ex.advance()
                                }
                                val cues = ArrayList<List<Any>>()
                                for (j in times.indices) {
                                    val tx = texts[j]
                                    if (tx.isBlank()) continue
                                    val next = if (j + 1 < times.size) times[j + 1] else times[j] + 4000L
                                    val cap = times[j] + maxOf(2000L, tx.length * 90L)
                                    val end = if (mime == "text/3gpp-tt") next else minOf(next, cap)
                                    if (end > times[j]) cues.add(listOf<Any>(times[j], end, tx))
                                }
                                if (cues.isNotEmpty()) {
                                    val mp = HashMap<String, Any>()
                                    mp["label"] = if (lang.isNotEmpty()) lang else "Track ${k + 1}"
                                    mp["cues"] = cues
                                    out.add(mp)
                                    k++
                                }
                            } catch (_: Throwable) {
                            } finally {
                                try { ex.release() } catch (_: Exception) {}
                            }
                        }
                    } catch (_: Throwable) {}
                    Handler(Looper.getMainLooper()).post { result.success(out) }
                }.start()
                return@setMethodCallHandler
            }
            if (call.method == "audio") {
                // Copies the sound of a video into its own file, no re-encoding:
                // AAC -> .m4a, MP3 -> .mp3, Opus -> .ogg
                val src = call.argument<String>("path") ?: ""
                val dst = call.argument<String>("out") ?: ""
                Thread {
                    var outPath: String? = null
                    var err: String? = null
                    var outFile: java.io.File? = null
                    val ex = android.media.MediaExtractor()
                    try {
                        ex.setDataSource(src)
                        var track = -1
                        var fmt: android.media.MediaFormat? = null
                        for (i in 0 until ex.trackCount) {
                            val f = ex.getTrackFormat(i)
                            val m = f.getString(android.media.MediaFormat.KEY_MIME) ?: ""
                            if (m.startsWith("audio/")) { track = i; fmt = f; break }
                        }
                        if (track < 0 || fmt == null) {
                            err = "noaudio"
                        } else {
                            ex.selectTrack(track)
                            val mime = fmt.getString(android.media.MediaFormat.KEY_MIME) ?: ""
                            val buf = java.nio.ByteBuffer.allocate(1 shl 20)
                            if (mime == "audio/mpeg") {
                                outFile = java.io.File("$dst.mp3")
                                java.io.FileOutputStream(outFile).use { os ->
                                    while (true) {
                                        buf.clear()
                                        val n = ex.readSampleData(buf, 0)
                                        if (n < 0) break
                                        val bytes = ByteArray(n)
                                        buf.rewind()
                                        buf.get(bytes, 0, n)
                                        os.write(bytes)
                                        ex.advance()
                                    }
                                }
                            } else if (mime == "audio/mp4a-latm" ||
                                (mime == "audio/opus" && Build.VERSION.SDK_INT >= 29)) {
                                val aac = mime == "audio/mp4a-latm"
                                outFile = java.io.File(if (aac) "$dst.m4a" else "$dst.ogg")
                                val mux = android.media.MediaMuxer(
                                    outFile.path,
                                    if (aac) android.media.MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
                                    else android.media.MediaMuxer.OutputFormat.MUXER_OUTPUT_OGG)
                                val ti = mux.addTrack(fmt)
                                mux.start()
                                val info = android.media.MediaCodec.BufferInfo()
                                try {
                                    while (true) {
                                        buf.clear()
                                        val n = ex.readSampleData(buf, 0)
                                        if (n < 0) break
                                        val key = if ((ex.sampleFlags and android.media.MediaExtractor.SAMPLE_FLAG_SYNC) != 0)
                                            android.media.MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                                        info.set(0, n, ex.sampleTime, key)
                                        mux.writeSampleData(ti, buf, info)
                                        ex.advance()
                                    }
                                } finally {
                                    try { mux.stop() } catch (_: Exception) {}
                                    mux.release()
                                }
                            } else {
                                err = "unsupported"
                            }
                            if (err == null) outPath = outFile?.path
                        }
                    } catch (t: Throwable) {
                        err = "error"
                    } finally {
                        try { ex.release() } catch (_: Exception) {}
                    }
                    if (err != null) { try { outFile?.delete() } catch (_: Exception) {} }
                    Handler(Looper.getMainLooper()).post {
                        if (err == null) result.success(outPath) else result.error(err!!, err, null)
                    }
                }.start()
                return@setMethodCallHandler
            }
            if (call.method != "extract") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val path = call.argument<String>("path") ?: ""
            val out = call.argument<String>("out") ?: ""
            val pw = call.argument<String>("password") ?: ""
            Thread {
                var count = 0
                var err: String? = null
                val root = java.io.File(out)
                fun target(name: String): java.io.File? {
                    val f = java.io.File(root, name.replace('\\', '/'))
                    val ok = f.canonicalPath.startsWith(root.canonicalPath + java.io.File.separator)
                    return if (ok) f else null
                }
                try {
                    root.mkdirs()
                    if (path.lowercase().endsWith(".zip")) {
                        // streamed one entry at a time: a big zip never sits in memory
                        java.util.zip.ZipFile(java.io.File(path)).use { z ->
                            val en = z.entries()
                            val buf = ByteArray(262144)
                            while (en.hasMoreElements()) {
                                val e = en.nextElement()
                                val f = target(e.name) ?: continue
                                if (e.isDirectory) {
                                    f.mkdirs()
                                } else {
                                    f.parentFile?.mkdirs()
                                    z.getInputStream(e).use { ins ->
                                        java.io.FileOutputStream(f).use { os ->
                                            while (true) {
                                                val n = ins.read(buf)
                                                if (n < 0) break
                                                os.write(buf, 0, n)
                                            }
                                        }
                                    }
                                    count++
                                }
                            }
                        }
                    } else if (path.lowercase().endsWith(".7z")) {
                        val raf = java.io.RandomAccessFile(path, "r")
                        val sz = if (pw.isEmpty())
                            org.apache.commons.compress.archivers.sevenz.SevenZFile(raf.channel)
                        else org.apache.commons.compress.archivers.sevenz.SevenZFile(raf.channel, pw.toCharArray())
                        sz.use { z ->
                            var e = z.nextEntry
                            while (e != null) {
                                val f = target(e.name)
                                if (f != null) {
                                    if (e.isDirectory) {
                                        f.mkdirs()
                                    } else {
                                        f.parentFile?.mkdirs()
                                        java.io.FileOutputStream(f).use { os ->
                                            val buf = ByteArray(65536)
                                            while (true) {
                                                val n = z.read(buf)
                                                if (n < 0) break
                                                os.write(buf, 0, n)
                                            }
                                        }
                                        count++
                                    }
                                }
                                e = z.nextEntry
                            }
                        }
                    } else {
                        val arc = if (pw.isEmpty()) com.github.junrar.Archive(java.io.File(path))
                        else com.github.junrar.Archive(java.io.File(path), pw)
                        arc.use { a ->
                            var h = a.nextFileHeader()
                            while (h != null) {
                                val f = target(h.fileName)
                                if (f != null) {
                                    if (h.isDirectory) {
                                        f.mkdirs()
                                    } else {
                                        f.parentFile?.mkdirs()
                                        java.io.FileOutputStream(f).use { os -> a.extractFile(h, os) }
                                        count++
                                    }
                                }
                                h = a.nextFileHeader()
                            }
                        }
                    }
                } catch (t: Throwable) {
                    err = t.toString()
                    try { root.deleteRecursively() } catch (_: Exception) {}
                }
                Handler(Looper.getMainLooper()).post {
                    if (err == null) result.success(count) else result.error("extract", err, null)
                }
            }.start()
        }

        // Name, version and icon of an APK file.
        MethodChannel(messenger, "drom/apk").setMethodCallHandler { call, result ->
            val path = call.argument<String>("path")
            Thread {
                var out: Map<String, Any?>? = null
                try {
                    val pm = ctx.packageManager
                    val pi = pm.getPackageArchiveInfo(path ?: "", 0)
                    val ai = pi?.applicationInfo
                    if (pi != null && ai != null) {
                        ai.sourceDir = path
                        ai.publicSourceDir = path
                        val label = pm.getApplicationLabel(ai).toString()
                        val dr = ai.loadIcon(pm)
                        val w = 160
                        val bmp = Bitmap.createBitmap(w, w, Bitmap.Config.ARGB_8888)
                        val cv = android.graphics.Canvas(bmp)
                        dr.setBounds(0, 0, w, w)
                        dr.draw(cv)
                        val bo = java.io.ByteArrayOutputStream()
                        bmp.compress(Bitmap.CompressFormat.PNG, 100, bo)
                        out = mapOf("label" to label, "version" to (pi.versionName ?: ""),
                            "icon" to bo.toByteArray())
                    }
                } catch (e: Exception) {
                    out = null
                }
                Handler(Looper.getMainLooper()).post { result.success(out) }
            }.start()
        }

        // Thumbnails and length of videos / songs, made by Android itself.
        MethodChannel(messenger, "drom/media").setMethodCallHandler { call, result ->
            if (call.method == "scan") {
                // a new file in Music / Movies: let the music app and gallery see it
                try {
                    val p = call.argument<String>("path")
                    if (p != null) {
                        android.media.MediaScannerConnection.scanFile(ctx, arrayOf(p), null, null)
                    }
                } catch (e: Exception) {
                }
                result.success(true)
            } else if (call.method == "mux") {
                val v = call.argument<String>("video")
                val a = call.argument<String>("audio")
                val o = call.argument<String>("out")
                val align = call.argument<Boolean>("align") ?: false
                Thread {
                    var ok = false
                    var msg = ""
                    var vx: android.media.MediaExtractor? = null
                    var ax: android.media.MediaExtractor? = null
                    var mx: android.media.MediaMuxer? = null
                    try {
                        vx = android.media.MediaExtractor()
                        vx.setDataSource(v!!)
                        ax = android.media.MediaExtractor()
                        ax.setDataSource(a!!)
                        var vi = -1
                        for (i in 0 until vx.trackCount) {
                            if (vx.getTrackFormat(i).getString(android.media.MediaFormat.KEY_MIME)== "video/avc") { vi = i; break }
                        }
                        var ai = -1
                        for (i in 0 until ax.trackCount) {
                            if (ax.getTrackFormat(i).getString(android.media.MediaFormat.KEY_MIME)== "audio/mp4a-latm") { ai = i; break }
                        }
                        if (vi >= 0 && ai >= 0) {
                            java.io.File(o!!).delete()
                            mx = android.media.MediaMuxer(o, android.media.MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
                            val vt = mx.addTrack(vx.getTrackFormat(vi))
                            val at = mx.addTrack(ax.getTrackFormat(ai))
                            vx.selectTrack(vi)
                            ax.selectTrack(ai)
                            mx.start()
                            val buf = java.nio.ByteBuffer.allocate(8 * 1024 * 1024)
                            val info = android.media.MediaCodec.BufferInfo()
                            // write picture and sound mixed in time order, so
                            // players find the sound next to the matching picture
                            var vN = 0
                            var aN = 0
                            var vLast = 0L
                            var aLast = 0L
                            val vs0 = vx.sampleTime
                            val as0 = ax.sampleTime
                            // raw AAC has no real times: start it with the picture
                            val shift = if (align && vs0 >= 0 && as0 >= 0) vs0 - as0 else 0L
                            val base = Math.min(if (vs0 < 0) Long.MAX_VALUE else vs0,
                                if (as0 < 0) Long.MAX_VALUE else as0 + shift)
                            while (true) {
                                val vtm = vx.sampleTime
                                val atm = if (ax.sampleTime < 0) -1L else ax.sampleTime + shift
                                if (vtm < 0 && atm < 0) break
                                val useV = atm < 0 || (vtm >= 0 && vtm <= atm)
                                val ex = if (useV) vx else ax
                                val tr = if (useV) vt else at
                                buf.clear()
                                val n = ex.readSampleData(buf, 0)
                                if (n < 0) {
                                    ex.advance()
                                    continue
                                }
                                info.offset = 0
                                info.size = n
                                info.presentationTimeUs = Math.max(0L, (if (useV) ex.sampleTime else ex.sampleTime + shift) - base)
                                info.flags = if ((ex.sampleFlags and android.media.MediaExtractor.SAMPLE_FLAG_SYNC) != 0)
                                    android.media.MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                                mx.writeSampleData(tr, buf, info)
                                if (useV) {
                                    vN++
                                    if (info.presentationTimeUs > vLast) vLast = info.presentationTimeUs
                                } else {
                                    aN++
                                    if (info.presentationTimeUs > aLast) aLast = info.presentationTimeUs
                                }
                                ex.advance()
                            }
                            mx.stop()
                            mx.release()
                            mx = null
                            // check the new file really holds picture and sound
                            val chk = android.media.MediaExtractor()
                            try {
                                chk.setDataSource(o)
                                var hv = false
                                var ha = false
                                for (i in 0 until chk.trackCount) {
                                    val m = chk.getTrackFormat(i).getString(android.media.MediaFormat.KEY_MIME) ?: ""
                                    if (m.startsWith("video/")) hv = true
                                    if (m.startsWith("audio/")) ha = true
                                }
                                ok = hv && ha
                                msg = "video " + vN + " frames " + (vLast / 1000000) + "s, sound " + aN +
                                    " parts " + (aLast / 1000000) + "s, sound file " +
                                    (java.io.File(a!!).length() / 1024) + " KB"
                                // sound far shorter than the picture: a broken file
                                if (ok && aLast < vLast * 0.9) ok = false
                            } finally {
                                chk.release()
                            }
                        }
                    } catch (e: Throwable) {
                        ok = false
                    } finally {
                        try { mx?.release() } catch (e: Exception) {}
                        try { vx?.release() } catch (e: Exception) {}
                        try { ax?.release() } catch (e: Exception) {}
                    }
                    Handler(Looper.getMainLooper()).post { result.success(if (ok) "" else (if (msg.isEmpty()) "no usable tracks" else msg)) }
                }.start()
            } else if (call.method != "info") {
                result.notImplemented()
            } else {
                val path = call.argument<String>("path")
                val audio = call.argument<Boolean>("audio") ?: false
                Thread {
                    var out: Map<String, Any?>? = null
                    try {
                        val r = MediaMetadataRetriever()
                        r.setDataSource(path)
                        val dur = r.extractMetadata(
                            MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                        var bmp: Bitmap? = null
                        if (audio) {
                            val pic = r.embeddedPicture
                            if (pic != null) {
                                val o = BitmapFactory.Options()
                                o.inSampleSize = 4
                                bmp = BitmapFactory.decodeByteArray(pic, 0, pic.size, o)
                            }
                            if (bmp == null) {
                                // no cover inside: a song that came from a video
                                // still has a picture track, so show a frame of it
                                try {
                                    val at = Math.min(dur * 1000 / 10, 8_000_000L)
                                    bmp = r.getFrameAtTime(at, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                                } catch (e: Exception) {
                                }
                            }
                        } else {
                            val at = Math.min(dur * 1000 / 10, 8_000_000L)
                            bmp = r.getFrameAtTime(at, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                        }
                        r.release()
                        var bytes: ByteArray? = null
                        if (bmp != null && bmp.width > 0) {
                            val w = 360
                            val h = Math.max(1, bmp.height * w / bmp.width)
                            val sc = if (bmp.width > w) Bitmap.createScaledBitmap(bmp, w, h, true) else bmp
                            val bo = java.io.ByteArrayOutputStream()
                            sc.compress(Bitmap.CompressFormat.JPEG, 72, bo)
                            bytes = bo.toByteArray()
                        }
                        out = mapOf("duration" to dur, "thumb" to bytes)
                    } catch (e: Exception) {
                        out = null
                    }
                    Handler(Looper.getMainLooper()).post { result.success(out) }
                }.start()
            }
        }

        // Video player: screen brightness, phone volume, keep screen on, PiP.
        val player = MethodChannel(messenger, "drom/player")
        player.setMethodCallHandler { call, result ->
            val a = current
            val am = ctx.getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
            try {
                when (call.method) {
                    "getBrightness" -> {
                        var b = a?.window?.attributes?.screenBrightness ?: -1f
                        if (b < 0f) {
                            b = try {
                                Settings.System.getInt(ctx.contentResolver,
                                    Settings.System.SCREEN_BRIGHTNESS) / 255f
                            } catch (e: Exception) { 0.5f }
                        }
                        result.success(b.toDouble())
                    }
                    "setBrightness" -> {
                        val v = (call.arguments as? Number)?.toFloat() ?: -1f
                        a?.runOnUiThread {
                            val lp = a.window.attributes
                            lp.screenBrightness = v
                            a.window.attributes = lp
                        }
                        result.success(true)
                    }
                    "getVolume" -> {
                        val max = am.getStreamMaxVolume(android.media.AudioManager.STREAM_MUSIC)
                        val cur = am.getStreamVolume(android.media.AudioManager.STREAM_MUSIC)
                        result.success(if (max > 0) cur.toDouble() / max else 0.5)
                    }
                    "setVolume" -> {
                        val v = (call.arguments as? Number)?.toDouble() ?: 0.5
                        val max = am.getStreamMaxVolume(android.media.AudioManager.STREAM_MUSIC)
                        am.setStreamVolume(android.media.AudioManager.STREAM_MUSIC,
                            Math.round(v * max).toInt(), 0)
                        result.success(true)
                    }
                    "keepOn" -> {
                        val on = call.arguments == true
                        a?.runOnUiThread {
                            if (on) a.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            else a.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        result.success(true)
                    }
                    "bgStart" -> {
                        val m = call.arguments as? Map<*, *>
                        val i = Intent(ctx, PlaybackService::class.java)
                        i.putExtra("title", (m?.get("title") as? String) ?: "SDM")
                        i.putExtra("playing", (m?.get("playing") as? Boolean) ?: true)
                        i.putExtra("pos", (m?.get("pos") as? Number)?.toLong() ?: 0L)
                        i.putExtra("dur", (m?.get("dur") as? Number)?.toLong() ?: 0L)
                        i.putExtra("speed", (m?.get("speed") as? Number)?.toFloat() ?: 1f)
                        i.putExtra("hasPrev", (m?.get("hasPrev") as? Boolean) ?: false)
                        i.putExtra("hasNext", (m?.get("hasNext") as? Boolean) ?: false)
                        androidx.core.content.ContextCompat.startForegroundService(ctx, i)
                        PlaybackService.onAction = { act ->
                            Handler(Looper.getMainLooper()).post {
                                playerChannel?.invokeMethod("bgAction", act)
                            }
                        }
                        result.success(true)
                    }
                    "frame" -> {
                        val path = call.argument<String>("path")
                        val ms = (call.argument<Number>("ms") ?: 0).toLong()
                        Thread {
                            var ok = false
                            try {
                                val r = MediaMetadataRetriever()
                                r.setDataSource(path)
                                val bmp = r.getFrameAtTime(ms * 1000, MediaMetadataRetriever.OPTION_CLOSEST)
                                r.release()
                                if (bmp != null) ok = saveShot(ctx, bmp)
                            } catch (e: Exception) {}
                            Handler(Looper.getMainLooper()).post { result.success(ok) }
                        }.start()
                    }
                    "bgStop" -> {
                        ctx.stopService(Intent(ctx, PlaybackService::class.java))
                        result.success(true)
                    }
                    "pip" -> {
                        if (a != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            a.enterPictureInPictureMode(
                                PictureInPictureParams.Builder()
                                    .setAspectRatio(Rational(16, 9)).build())
                            result.success(true)
                        } else result.success(false)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.success(false)
            }
        }
        playerChannel = player
        // headphones pulled out / bluetooth lost: tell the player to pause
        try {
            ctx.registerReceiver(object : android.content.BroadcastReceiver() {
                override fun onReceive(c: Context?, i: Intent?) {
                    playerChannel?.invokeMethod("noisy", null)
                }
            }, IntentFilter(android.media.AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        } catch (e: Exception) {}

        // Download notifications + foreground service.
        val notify = MethodChannel(messenger, "drom/notify")
        notify.setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    @Suppress("UNCHECKED_CAST")
                    val map = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                    val bundle = DownloadService.bundleOf(map)
                    val svc = DownloadService.instance
                    if (svc != null) {
                        svc.show(bundle)
                        result.success(true)
                    } else {
                        try {
                            val i = Intent(ctx, DownloadService::class.java)
                                .setAction(DownloadService.ACTION_UPDATE)
                                .putExtras(bundle)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                ctx.startForegroundService(i)
                            } else {
                                ctx.startService(i)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                }
                "stop" -> {
                    DownloadService.stopNow()
                    result.success(true)
                }
                "done" -> {
                    @Suppress("UNCHECKED_CAST")
                    val map = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                    showDone(ctx, map)
                    result.success(true)
                }
                "enabled" -> {
                    result.success(NotificationManagerCompat.from(ctx).areNotificationsEnabled())
                }
                "openSettings" -> {
                    try {
                        val i = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, ctx.packageName)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        ctx.startActivity(i)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }
        notifyChannel = notify
        DownloadService.onAction = { action -> notifyChannel?.invokeMethod("onAction", action) }
    }

    /** "Download complete / failed" (and test) notifications, built from the user's settings. */
    private fun showDone(ctx: Context, m: Map<String, Any?>) {
        try {
            val id = (m["id"] as? Number)?.toInt() ?: return
            val sound = m["sound"] as? Boolean ?: true
            val vibrate = m["vibrate"] as? Boolean ?: true
            val popup = m["popup"] as? Boolean ?: true
            val failed = m["failed"] == true
            val visibility =
                (m["visibility"] as? Number)?.toInt() ?: NotificationCompat.VISIBILITY_PUBLIC
            val channel = DownloadService.doneChannelId(ctx, sound, vibrate, popup)

            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            val open = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?.apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NEW_TASK)
                // tapping a finished download opens the file
                (m["openKey"] as? String)?.let { putExtra(EXTRA_OPEN, it) }
            }

            var defaults = 0
            if (sound) defaults = defaults or Notification.DEFAULT_SOUND
            if (vibrate) defaults = defaults or Notification.DEFAULT_VIBRATE

            val title = m["title"] as? String ?: "SDM"
            val text = m["text"] as? String ?: ""
            val builder = NotificationCompat.Builder(ctx, channel)
                .setSmallIcon(
                    if (failed) android.R.drawable.stat_notify_error
                    else android.R.drawable.stat_sys_download_done
                )
                .setContentTitle(title)
                .setContentText(text)
                .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                .setAutoCancel(true)
                .setPriority(
                    if (popup) NotificationCompat.PRIORITY_HIGH
                    else NotificationCompat.PRIORITY_DEFAULT
                )
                .setDefaults(defaults)
                .setVisibility(visibility)
                .setCategory(NotificationCompat.CATEGORY_STATUS)
            if (open != null) {
                builder.setContentIntent(PendingIntent.getActivity(ctx, id, open, flags))
            }
            NotificationManagerCompat.from(ctx).notify(id, builder.build())
        } catch (_: Exception) {
            // no notification permission: ignore
        }
    }

    private fun signerHashes(pi: android.content.pm.PackageInfo): Set<String> {
        val out = HashSet<String>()
        val md = { b: ByteArray ->
            MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it) }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pi.signingInfo?.apkContentsSigners?.forEach { out.add(md(it.toByteArray())) }
        } else {
            @Suppress("DEPRECATION")
            pi.signatures?.forEach { out.add(md(it.toByteArray())) }
        }
        return out
    }

    private fun apkCompat(ctx: Context, path: String?): String {
        if (path == null) return "invalid"
        try {
            val pm = ctx.packageManager
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
                PackageManager.GET_SIGNING_CERTIFICATES
            else
                @Suppress("DEPRECATION") PackageManager.GET_SIGNATURES
            val archive = pm.getPackageArchiveInfo(path, flags) ?: return "invalid"
            if (archive.packageName != ctx.packageName) return "package"
            val mine = pm.getPackageInfo(ctx.packageName, flags)
            val a = signerHashes(archive)
            val b = signerHashes(mine)
            if (a.isEmpty() || b.isEmpty()) return "ok" // cannot tell: let Android decide
            return if (a == b) "ok" else "signature"
        } catch (e: Exception) {
            return "ok"
        }
    }

    private fun onUnmeteredLink(ctx: Context): Boolean {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val net = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(net) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        sharedText(intent)?.let { shareChannel?.invokeMethod("onShared", it) }
        openKey(intent)?.let { shareChannel?.invokeMethod("onOpen", it) }
    }

    // "Share" -> SDM gives the link as text; tapping a link and choosing
    // SDM ("Open with") gives it as the intent data.
    private fun sharedText(i: Intent?): String? {
        if (i == null) return null
        return when (i.action) {
            Intent.ACTION_SEND -> i.getStringExtra(Intent.EXTRA_TEXT)
            Intent.ACTION_VIEW -> {
                val u = i.data
                if (u != null && (u.scheme == "http" || u.scheme == "https")) u.toString() else null
            }
            else -> null
        }
    }

    private fun openKey(i: Intent?): String? = i?.getStringExtra(EXTRA_OPEN)
}
