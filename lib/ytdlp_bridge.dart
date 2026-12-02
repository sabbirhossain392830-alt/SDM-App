import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'video_sheet.dart';

/// Marks a download that is done by yt-dlp (the value is the format choice).
const String kYtdlpKey = 'x-sdm-ytdlp';

/// Marks that yt-dlp should save only the sound.
const String kYtdlpAudioKey = 'x-sdm-ytdlp-audio';

/// What yt-dlp (the Android library) says about a link.
class YtDlpInfo {
  final String title;
  final String uploader;
  final int seconds;
  final String? thumbnail;
  final List<SheetChoice> videos;
  final List<SheetChoice> audios;
  const YtDlpInfo(this.title, this.uploader, this.seconds, this.thumbnail,
      this.videos, this.audios);
}

class YtDlp {
  static const _chan = MethodChannel('drom/ytdlp');
  static final Map<String, void Function(double percent)> _listeners = {};
  static bool _wired = false;

  static void _wire() {
    if (_wired) return;
    _wired = true;
    _chan.setMethodCallHandler((call) async {
      if (call.method == 'progress') {
        final m = call.arguments as Map;
        final cb = _listeners[m['id'] as String];
        final p = (m['p'] as num?)?.toDouble();
        if (cb != null && p != null) cb(p);
      }
      return null;
    });
  }

  /// Runs the download; completes when the file is saved, throws if it fails.
  static Future<void> download(String id, String url, List<List<String>> args,
      void Function(double percent) onProgress) async {
    _wire();
    _listeners[id] = onProgress;
    try {
      await _chan.invokeMethod<bool>(
          'download', {'id': id, 'url': url, 'args': args});
    } on PlatformException catch (e) {
      throw e.message ?? 'yt-dlp failed';
    } finally {
      _listeners.remove(id);
    }
  }

  static Future<void> cancel(String id) async {
    try {
      await _chan.invokeMethod<bool>('cancel', {'id': id});
    } catch (_) {}
  }

  static int _int(Object? v) => v is num ? v.round() : 0;

  /// Asks yt-dlp what can be downloaded from [url]. Throws if it cannot read it.
  static Future<YtDlpInfo> info(String url) async {
    _wire();
    String? raw;
    try {
      raw = await _chan.invokeMethod<String>('info', {'url': url});
    } on PlatformException catch (e) {
      throw e.message ?? 'yt-dlp failed';
    }
    if (raw == null || raw.trim().isEmpty) throw 'No answer from yt-dlp';
    // the answer can have other text lines before the JSON
    final start = raw.indexOf('{');
    final j = jsonDecode(start > 0 ? raw.substring(start) : raw)
        as Map<String, dynamic>;

    int size(Map f) {
      final a = _int(f['filesize']);
      return a > 0 ? a : _int(f['filesize_approx']);
    }

    bool has(Object? codec) =>
        codec is String && codec.isNotEmpty && codec != 'none';

    // No ffmpeg in this build, so only ready-made files can be used: video +
    // sound in one file, or a sound-only m4a file.
    final formats =
        ((j['formats'] as List?) ?? const []).whereType<Map>().toList();
    final bestAt = <int, int>{}; // height -> size
    var audioBytes = 0;
    var hasAudio = false;
    for (final f in formats) {
      final vc = has(f['vcodec']), ac = has(f['acodec']);
      if (vc && ac) {
        final h = _int(f['height']);
        if (h >= 144) {
          final s = size(f);
          if (!bestAt.containsKey(h) || s > bestAt[h]!) bestAt[h] = s;
        }
      } else if (!vc && ac && '${f['ext']}' == 'm4a') {
        hasAudio = true;
        final s = size(f);
        if (s > audioBytes) audioBytes = s;
      }
    }
    final heights = bestAt.keys.toList()..sort((a, b) => b.compareTo(a));
    final videos = <SheetChoice>[
      for (final h in heights.take(4))
        SheetChoice(
          label: '${h}p',
          note: 'MP4',
          url: url, // the page link; yt-dlp finds the real file itself
          bytes: bestAt[h]! > 0 ? bestAt[h]! : -1,
          ext: 'mp4',
          mime: 'video/mp4',
          ytdlp: 'b[height=$h][ext=mp4]/b[height=$h]',
        ),
    ];
    final audios = <SheetChoice>[
      if (hasAudio)
        SheetChoice(
          label: 'Audio',
          note: 'M4A',
          url: url,
          bytes: audioBytes > 0 ? audioBytes : -1,
          ext: 'm4a',
          mime: 'audio/mp4',
          audio: true,
          ytdlp: 'ba[ext=m4a]',
        ),
    ];
    return YtDlpInfo(
      (j['title'] as String?) ?? '',
      ((j['uploader'] ?? j['channel']) as String?) ?? '',
      _int(j['duration']),
      j['thumbnail'] as String?,
      videos,
      audios,
    );
  }
}

int _top(List<SheetChoice> v) {
  var best = 0;
  for (final c in v) {
    final n = int.tryParse(c.label.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
    if (n > best) best = n;
  }
  return best;
}

/// Asks yt-dlp for more qualities. Gives the better lists only when yt-dlp
/// offers a quality above [above] pixels high; otherwise null (nothing
/// changes). Never throws.
Future<SheetData?> ytdlpUpgrade(String link, SheetData base,
    {required int above}) async {
  try {
    final i = await YtDlp.info(link);
    if (_top(i.videos) <= above) return null;
    return SheetData(
      title: base.title,
      byline: base.byline,
      thumbnail: base.thumbnail,
      videos: i.videos,
      audios: i.audios,
    );
  } catch (_) {
    return null;
  }
}
