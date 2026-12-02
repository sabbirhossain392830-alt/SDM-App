import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'video_sheet.dart';

/// True for a YouTube page link (youtube.com, youtu.be, ...).
bool isYoutubeLink(String url) {
  final host = (Uri.tryParse(url)?.host ?? '').toLowerCase();
  const hosts = ['youtube.com', 'youtu.be', 'youtube-nocookie.com'];
  return hosts.any((h) => host == h || host.endsWith('.$h'));
}

// The package changes some field names between versions, so the uncertain
// ones are read safely (a missing field gives a default, never a crash).

int _height(Object stream) {
  try {
    final h = (stream as dynamic).videoResolution.height;
    if (h is int && h > 0) return h;
  } catch (_) {}
  try {
    final q = (stream as dynamic).videoQualityLabel;
    if (q is String) {
      final m = RegExp(r'\d+').firstMatch(q);
      if (m != null) return int.parse(m.group(0)!);
    }
  } catch (_) {}
  return 0;
}

String _fmtDuration(Duration? d) {
  if (d == null || d.inSeconds <= 0) return '';
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '${d.inMinutes}:$s';
}

/// The picture of the video, known from the link alone (no waiting).
String? _previewThumb(String link) {
  try {
    return 'https://i.ytimg.com/vi/${VideoId(link).value}/mqdefault.jpg';
  } catch (_) {
    return null;
  }
}

/// Streams that contain video AND sound in one file. The normal way is tried
/// first; only if it gives nothing, other player types are tried one by one.
/// (The separate audio / HD streams are not used: YouTube refuses them.)
Future<List<MuxedStreamInfo>> _muxed(YoutubeExplode yt, VideoId id) async {
  final attempts = <List<YoutubeApiClient>?>[
    null,
    [YoutubeApiClient.androidVr],
    [YoutubeApiClient.tv],
    [YoutubeApiClient.ios],
    [YoutubeApiClient.safari],
    [YoutubeApiClient.android],
  ];
  Object? lastError;
  // two rounds: a short network hiccup then does not fail the whole load
  for (final clients in [...attempts, ...attempts.take(2)]) {
    try {
      final m = clients == null
          ? await yt.videos.streams.getManifest(id)
          : await yt.videos.streams.getManifest(id, ytClients: clients);
      final list = m.muxed.toList();
      if (list.isNotEmpty) return list;
    } catch (e) {
      lastError = e;
    }
  }
  throw lastError ?? StateError('No streams were returned for this video.');
}

/// Title and channel from YouTube's public oEmbed answer, for when the
/// package could not read the video page.
Future<({String title, String author})?> _oembed(String link) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 6);
  try {
    final u = Uri.https('www.youtube.com', '/oembed',
        {'url': link, 'format': 'json'});
    final req = await c.getUrl(u).timeout(const Duration(seconds: 8));
    final res = await req.close().timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) return null;
    final body = await res
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 8));
    final j = jsonDecode(body) as Map<String, dynamic>;
    final t = (j['title'] as String?)?.trim() ?? '';
    if (t.isEmpty) return null;
    return (title: t, author: (j['author_name'] as String?) ?? '');
  } catch (_) {
    return null;
  } finally {
    c.close(force: true);
  }
}

// YouTube's "Quest VR" player gives audio-only links that need no sign-in
// token, but they work only when the download says it is the same player
// (same name and version as in the request). So the request is made here.
const _vrVersion = '1.65.10';
const _vrUa = 'com.google.android.apps.youtube.vr.oculus/$_vrVersion '
    '(Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip';

/// Reads up to [len] bytes from [from] and gives the HTTP status (-1 = failed)
/// and how many bytes came.
Future<(int, int)> _readRange(String url, int from, int len) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await c.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 10));
    req.headers.set('User-Agent', _vrUa);
    req.headers.set('Range', 'bytes=$from-${from + len - 1}');
    final res = await req.close().timeout(const Duration(seconds: 10));
    var n = 0;
    await for (final part in res.timeout(const Duration(seconds: 15))) {
      n += part.length;
    }
    return (res.statusCode, n);
  } catch (_) {
    return (-1, 0);
  } finally {
    c.close(force: true);
  }
}

/// The real audio-only file (M4A). Returned only if a test shows that the
/// start, the middle and the end of it can all be read; otherwise null.
Future<SheetChoice?> _realAudio(String videoId, List<String> why) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await c
        .postUrl(Uri.parse('https://www.youtube.com/youtubei/v1/player?prettyPrint=false'))
        .timeout(const Duration(seconds: 10));
    req.headers
      ..set('Content-Type', 'application/json')
      ..set('User-Agent', _vrUa)
      ..set('X-YouTube-Client-Name', '28')
      ..set('X-YouTube-Client-Version', _vrVersion);
    req.add(utf8.encode(jsonEncode({
      'context': {
        'client': {
          'clientName': 'ANDROID_VR',
          'clientVersion': _vrVersion,
          'deviceMake': 'Oculus',
          'deviceModel': 'Quest 3',
          'osName': 'Android',
          'osVersion': '12L',
          'androidSdkVersion': 32,
          'hl': 'en',
          'gl': 'US',
        }
      },
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
    })));
    final res = await req.close().timeout(const Duration(seconds: 12));
    final body = await res
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 12));
    why.add('player ${res.statusCode}');
    if (res.statusCode != 200) return null;
    final j = jsonDecode(body) as Map<String, dynamic>;
    why.add('status ${j['playabilityStatus']?['status']}');
    final fmts = ((j['streamingData']?['adaptiveFormats']) as List?) ?? const [];
    Map<String, dynamic>? best;
    for (final f in fmts.whereType<Map<String, dynamic>>()) {
      final mime = (f['mimeType'] as String?) ?? '';
      if (!mime.startsWith('audio/mp4') || f['url'] is! String) continue;
      if (best == null ||
          ((f['bitrate'] as num?) ?? 0) > ((best['bitrate'] as num?) ?? 0)) {
        best = f;
      }
    }
    final withUrl = fmts
        .whereType<Map<String, dynamic>>()
        .where((f) => ((f['mimeType'] as String?) ?? '').startsWith('audio/') && f['url'] is String)
        .length;
    why.add('audio links $withUrl/${fmts.length}');
    if (best == null) return null;
    final url = best['url'] as String;
    final size = int.tryParse('${best['contentLength']}') ?? 0;
    why.add('size $size');
    if (size < 100000) return null;

    // the test: start, middle and end must all be readable
    const probe = 200000;
    final r = await Future.wait([
      _readRange(url, 0, probe),
      _readRange(url, size ~/ 2, probe),
      _readRange(url, size - probe, probe),
    ]);
    why.add('test ${r.map((x) => '${x.$1}/${x.$2 ~/ 1000}k').join(' ')}');
    for (final x in r) {
      if (!(x.$1 == 200 || x.$1 == 206) || x.$2 < probe ~/ 2) return null;
    }
    return SheetChoice(
      label: 'Audio',
      note: 'M4A',
      url: url,
      bytes: size,
      ext: 'm4a',
      mime: 'audio/mp4',
      audio: true,
      headers: {'User-Agent': _vrUa},
      ranged: true,
    );
  } catch (e) {
    why.add('error ${e.toString().split('\n').first}');
    return null;
  } finally {
    c.close(force: true);
  }
}

/// Swaps the "sound of a small video" for the real audio file when the real
/// one passes its test. Never throws.
Future<SheetData?> _audioUpgrade(SheetData base, String videoId) async {
  final why = <String>[];
  final a = await _realAudio(videoId, why);
  if (a == null) {
    // nothing better found: the reason is shown in small print
    return SheetData(
      title: base.title,
      byline: base.byline,
      thumbnail: base.thumbnail,
      videos: const [],
      audios: const [],
      note: 'Audio check: ${why.join(' | ')}',
    );
  }
  return SheetData(
    title: base.title,
    byline: base.byline,
    thumbnail: base.thumbnail,
    videos: base.videos,
    audios: [a],
  );
}

Future<SheetData> _load(String link) async {
  final yt = YoutubeExplode();
  try {
    final uri = Uri.tryParse(link);
    final inList = uri != null && uri.queryParameters.containsKey('list');
    final VideoId id;
    try {
      id = VideoId(link);
    } catch (_) {
      throw SheetError(inList
          ? 'This is a playlist link. Open one video and share its link.'
          : 'This YouTube link does not point to a video.');
    }
    // title / channel and the stream list are asked at the same time
    final infoF = yt.videos.get(id).then<Video?>((v) => v).catchError((_) => null);
    final muxedF = _muxed(yt, id);
    final muxedAll = await muxedF;
    final video = await infoF;
    final alt = video == null ? await _oembed(link) : null;

    muxedAll.sort((a, b) {
      final c = _height(b).compareTo(_height(a));
      return c != 0 ? c : b.size.totalBytes.compareTo(a.size.totalBytes);
    });

    final videos = <SheetChoice>[];
    final seen = <int>{};
    for (final s in muxedAll) {
      final h = _height(s);
      if (!seen.add(h)) continue;
      final ext = s.container.name.toLowerCase();
      videos.add(SheetChoice(
        label: h > 0 ? '${h}p' : 'Video',
        note: ext.toUpperCase(),
        url: s.url.toString(),
        bytes: s.size.totalBytes,
        ext: ext,
        mime: 'video/$ext',
      ));
    }

    // Sound only: YouTube refuses the real audio streams, so the sound is
    // taken from the smallest video file (saved as .m4a).
    final audios = <SheetChoice>[];
    final small = muxedAll.where((s) => s.size.totalBytes > 0).toList()
      ..sort((a, b) => a.size.totalBytes.compareTo(b.size.totalBytes));
    if (small.isNotEmpty) {
      final s = small.first;
      audios.add(SheetChoice(
        label: 'Audio',
        note: 'M4A',
        url: s.url.toString(),
        bytes: s.size.totalBytes,
        ext: 'm4a',
        mime: 'audio/mp4',
        audio: true,
      ));
    }

    String? thumb = _previewThumb(link);
    try {
      thumb = video?.thumbnails.mediumResUrl ?? thumb;
    } catch (_) {}

    final base = SheetData(
      title: video?.title ?? alt?.title ?? 'YouTube video',
      byline: [
        if (video != null && video.author.isNotEmpty) video.author,
        if (video == null && (alt?.author ?? '').isNotEmpty) alt!.author,
        if (video != null) _fmtDuration(video.duration),
        if (inList) 'only this video',
      ].where((e) => e.isNotEmpty).join('  ·  '),
      thumbnail: thumb,
      videos: videos,
      audios: audios,
    );
    // in the background: look for the real (small) audio file
    return SheetData(
      title: base.title,
      byline: base.byline,
      thumbnail: base.thumbnail,
      videos: base.videos,
      audios: base.audios,
      upgrade: _audioUpgrade(base, id.value),
    );
  } finally {
    yt.close();
  }
}

/// Bottom sheet: shows the video and what can be downloaded.
Future<void> showYoutubeSheet(BuildContext context, String link) {
  return showVideoSheet(
    context,
    source: 'YouTube',
    previewThumb: _previewThumb(link),
    load: () => _load(link),
  );
}
