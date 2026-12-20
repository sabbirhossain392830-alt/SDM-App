import 'dart:io';
import 'dart:async';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n.dart';
import 'download_manager.dart';
import 'link_intake.dart' show rootNavigatorKey;
import 'player/player_screen.dart' show isPlayable, playInSdm;
import 'media_thumb.dart';
import 'models.dart' show formatBytes;
import 'open_file.dart' show openExternal;

/// What to do with a downloaded zip: unzip it here, or open it elsewhere.
Future<void> zipActions(String path) async {
  final ctx = rootNavigatorKey.currentContext;
  if (ctx == null) return openExternal(path);
  final name = path.split('/').last;
  int size = 0;
  try {
    size = File(path).lengthSync();
  } catch (_) {}
  final ext = name.contains('.') ? name.split('.').last.toUpperCase() : 'ZIP';
  final pick = await showModalBottomSheet<String>(
    context: ctx,
    showDragHandle: true,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (c) {
      final cs = Theme.of(c).colorScheme;
      Widget action(
              IconData icon, String title, String sub, String key,
              {bool primary = false}) =>
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Material(
              color: primary
                  ? cs.primary
                  : cs.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(18),
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () => Navigator.pop(c, key),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 14),
                  child: Row(children: [
                    Icon(icon,
                        size: 28,
                        color: primary ? cs.onPrimary : cs.primary),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title,
                                style: TextStyle(
                                    fontSize: 16.5,
                                    fontWeight: FontWeight.w700,
                                    color: primary ? cs.onPrimary : null)),
                            if (sub.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(sub,
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: primary
                                            ? cs.onPrimary
                                                .withValues(alpha: 0.85)
                                            : cs.onSurfaceVariant)),
                              ),
                          ]),
                    ),
                  ]),
                ),
              ),
            ),
          );
      return SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Row(children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                    color: const Color(0xFFF59E0B).withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(16)),
                child: const Icon(Icons.folder_zip_rounded,
                    color: Color(0xFFF59E0B), size: 30),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              height: 1.25)),
                      const SizedBox(height: 3),
                      Text('$ext  ·  ${formatBytes(size)}',
                          style: TextStyle(
                              fontSize: 13, color: cs.onSurfaceVariant)),
                    ]),
              ),
            ]),
          ),
          action(Icons.unarchive_rounded, tr('Extract here'),
              tr('Unzip into a new folder next to the file'), 'x',
              primary: true),
          action(Icons.auto_delete_rounded, tr('Extract and delete the zip'),
              tr('Frees the space of the zip when it is done'), 'xd'),
          action(Icons.open_in_new_rounded, tr('Open with another app'), '',
              'o'),
          const SizedBox(height: 12),
        ]),
      );
    },
  );
  if (pick == 'x') {
    await extractZip(path);
  } else if (pick == 'xd') {
    await extractZip(path, deleteZip: true);
  } else if (pick == 'o') {
    await openExternal(path);
  }
}

String _outFolder(String zipPath) {
  final cut = zipPath.lastIndexOf('/');
  final dir = zipPath.substring(0, cut);
  var base = zipPath.substring(cut + 1);
  final dot = base.lastIndexOf('.');
  if (dot > 0) base = base.substring(0, dot);
  var out = '$dir/$base';
  var n = 1;
  while (Directory(out).existsSync()) {
    out = '$dir/$base ($n)';
    n++;
  }
  return out;
}

/// Runs in a background isolate. Returns the number of files written.
int _unzipJob(List<String> a) {
  final zip = a[0], out = a[1];
  final pw = a[2].isEmpty ? null : a[2];
  try {
    extractFileToDisk(zip, out, password: pw);
  } catch (e) {
    try {
      Directory(out).deleteSync(recursive: true);
    } catch (_) {}
    rethrow;
  }
  var n = 0;
  for (final e in Directory(out).listSync(recursive: true)) {
    if (e is File) n++;
  }
  return n;
}

Future<void> extractZip(String path,
    {String password = '', bool deleteZip = false}) async {
  final ctx = rootNavigatorKey.currentContext;
  if (ctx == null) return;
  final out = _outFolder(path);
  // progress = size written so far / size of the archive (video archives are
  // mostly stored as they are, so this is close to the real figure)
  final prog = ValueNotifier<double>(0);
  final info = ValueNotifier<String>('');
  final started = DateTime.now();
  final total = File(path).lengthSync().clamp(1, 1 << 62);
  final poll = Timer.periodic(const Duration(milliseconds: 400), (_) {
    try {
      var done = 0;
      final d = Directory(out);
      if (d.existsSync()) {
        for (final e in d.listSync(recursive: true)) {
          if (e is File) done += e.lengthSync();
        }
      }
      prog.value = (done / total).clamp(0.0, 0.97);
      final secs = DateTime.now().difference(started).inMilliseconds / 1000;
      final sp = secs > 0.5 ? done / secs : 0.0;
      info.value =
          '${formatBytes(done)} / ${formatBytes(total)}${sp > 0 ? '  ·  ${formatBytes(sp)}/s' : ''}';
    } catch (_) {}
  });
  showDialog<void>(
    context: ctx,
    barrierDismissible: false,
    barrierColor: Colors.black54,
    builder: (_) => PopScope(
      canPop: false,
      child: _ExtractingDialog(
          name: path.split('/').last, progress: prog, info: info),
    ),
  );
  int? count;
  Object? err;
  try {
    final low = path.toLowerCase();
    if (low.endsWith('.7z') || low.endsWith('.rar')) {
      count = await const MethodChannel('drom/archive').invokeMethod<int>(
          'extract', {'path': path, 'out': out, 'password': password});
    } else {
      // plain zips are unpacked natively, entry by entry (no memory spike);
      // password zips, or anything the native side rejects, use the Dart way
      if (password.isEmpty) {
        try {
          count = await const MethodChannel('drom/archive').invokeMethod<int>(
              'extract', {'path': path, 'out': out, 'password': ''});
        } catch (_) {
          count = null;
          try {
            final d = Directory(out);
            if (d.existsSync()) d.deleteSync(recursive: true);
          } catch (_) {}
        }
      }
      count ??= await compute(_unzipJob, [path, out, password]);
    }
  } catch (e) {
    err = e;
  }
  poll.cancel();
  final c2 = rootNavigatorKey.currentContext;
  if (c2 == null) return;
  Navigator.of(c2, rootNavigator: true).pop(); // progress dialog
  if (!c2.mounted) return;
  if (err == null) {
    final media = <String>[];
    try {
      for (final e in Directory(out).listSync(recursive: true)) {
        if (e is File && isPlayable(e.path)) media.add(e.path);
      }
      media.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    } catch (_) {}
    await DownloadManager.instance.addExtracted(path, media);
    var zipDeleted = false;
    if (deleteZip) {
      try {
        final dm = DownloadManager.instance;
        final gone = dm.items.where((i) => i.savePath == path).toList();
        if (gone.isNotEmpty) {
          await dm.removeMany(gone, deleteFiles: true);
        } else {
          await File(path).delete();
        }
        zipDeleted = !File(path).existsSync();
      } catch (_) {}
    }
    var outSize = 0;
    try {
      for (final e in Directory(out).listSync(recursive: true)) {
        if (e is File) outSize += e.lengthSync();
      }
    } catch (_) {}
    if (!c2.mounted) return;
    await showModalBottomSheet<void>(
      context: c2,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (c) => _ExtractedSheet(
          count: count ?? 0,
          out: out,
          media: media,
          size: outSize,
          zipDeleted: zipDeleted),
    );
    return;
  }
  // wrong / missing password, or a damaged zip: offer a password retry
  final field = TextEditingController();
  final retry = await showDialog<bool>(
    context: c2,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.lock_outline_rounded),
      title: const T('Could not extract'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const T('The file may be damaged or protected by a password.'),
        const SizedBox(height: 14),
        TextField(
          controller: field,
          obscureText: true,
          decoration: InputDecoration(hintText: tr('Password')),
        ),
      ]),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const T('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const T('Try again')),
      ],
    ),
  );
  if (retry == true && field.text.isNotEmpty) {
    await extractZip(path, password: field.text, deleteZip: deleteZip);
  }
}

/// Plain dark card: Extracting "name", a short note and a real progress bar.
class _ExtractingDialog extends StatelessWidget {
  final String name;
  final ValueListenable<double> progress;
  final ValueListenable<String> info;
  const _ExtractingDialog(
      {required this.name, required this.progress, required this.info});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Material(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(28),
        child: Container(
          width: 320,
          padding: const EdgeInsets.fromLTRB(26, 26, 26, 28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text('${tr('Extracting')} "$name"',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 21, height: 1.35)),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: T('This will take a few moments',
                  style: TextStyle(fontSize: 15, color: cs.onSurfaceVariant)),
            ),
            const SizedBox(height: 22),
            ValueListenableBuilder<double>(
              valueListenable: progress,
              builder: (_, v, __) => Column(children: [
                Row(children: [
                  Text('${(v * 100).floor()}%',
                      style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          color: cs.primary)),
                  const Spacer(),
                  ValueListenableBuilder<String>(
                    valueListenable: info,
                    builder: (_, t, __) => Flexible(
                      child: Text(t,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12.5, color: cs.onSurfaceVariant)),
                    ),
                  ),
                ]),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(value: v, minHeight: 8),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Shown when unzipping is done: the videos / songs inside, tap to play.
class _ExtractedSheet extends StatelessWidget {
  final int count;
  final String out;
  final List<String> media;
  final int size;
  final bool zipDeleted;
  const _ExtractedSheet(
      {required this.count,
      required this.out,
      required this.media,
      this.size = 0,
      this.zipDeleted = false});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.75),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 550),
            curve: Curves.elasticOut,
            builder: (_, v, child) => Transform.scale(scale: v, child: child),
            child: const Icon(Icons.check_circle_rounded,
                color: Color(0xFF2EB67D), size: 56),
          ),
          const SizedBox(height: 10),
          const T('Extracted',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text('$count ${tr('files')}  ·  ${formatBytes(size)}',
              style: TextStyle(color: cs.onSurfaceVariant)),
          if (zipDeleted)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: T('Zip deleted',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: cs.primary)),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 6, 24, 8),
            child: Text(out,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ),
          if (media.isNotEmpty) ...[
            const Divider(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Align(
                alignment: Alignment.centerLeft,
                child: T('Tap a video to play',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant)),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                children: [
                  for (final p in media)
                    ListTile(
                      dense: true,
                      leading: MediaThumb(path: p, size: 48),
                      title: Text(p.split('/').last,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(_sizeOf(p),
                          style: TextStyle(
                              fontSize: 12, color: cs.onSurfaceVariant)),
                      trailing: Icon(Icons.play_circle_outline_rounded,
                          color: cs.primary),
                      onTap: () {
                        Navigator.pop(context);
                        playInSdm(p);
                      },
                    ),
                ],
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const T('Done')),
            ),
          ),
        ]),
      ),
    );
  }
}

String _sizeOf(String p) {
  try {
    return formatBytes(File(p).lengthSync());
  } catch (_) {
    return '';
  }
}
