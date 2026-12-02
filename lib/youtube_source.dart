import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'download_manager.dart' show kRangeParamKey;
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
String _vrUa(String v) => 'com.google.android.apps.youtube.vr.oculus/$v '
    '(Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip';

/// Reads up to [len] bytes from [from] and gives the HTTP status (-1 = failed)
/// and how many bytes came.
Future<(int, int)> _readRange(String url, String ua, int from, int len,
    {bool byParam = false}) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    var target = Uri.parse(url);
    if (byParam) {
      // the piece is asked for inside the link instead of a Range header
      target = target.replace(queryParameters: {
        ...target.queryParameters,
        'range': '$from-${from + len - 1}',
      });
    }
    final req = await c.getUrl(target).timeout(const Duration(seconds: 10));
    req.headers.set('User-Agent', ua);
    if (!byParam) req.headers.set('Range', 'bytes=$from-${from + len - 1}');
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

/// One player request. Gives the answer as a map, or null.
Future<Map<String, dynamic>?> _player(
    String videoId, String version, String? visitor, List<String> why) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await c
        .postUrl(Uri.parse('https://www.youtube.com/youtubei/v1/player?prettyPrint=false'))
        .timeout(const Duration(seconds: 10));
    req.headers
      ..set('Content-Type', 'application/json')
      ..set('User-Agent', _vrUa(version))
      ..set('X-YouTube-Client-Name', '28')
      ..set('X-YouTube-Client-Version', version);
    if (visitor != null) req.headers.set('X-Goog-Visitor-Id', visitor);
    req.add(utf8.encode(jsonEncode({
      'context': {
        'client': {
          'clientName': 'ANDROID_VR',
          'clientVersion': version,
          'deviceMake': 'Oculus',
          'deviceModel': 'Quest 3',
          'osName': 'Android',
          'osVersion': '12L',
          'androidSdkVersion': 32,
          'hl': 'en',
          'gl': 'US',
          if (visitor != null) 'visitorData': visitor,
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
    if (res.statusCode != 200) {
      why.add('v$version player ${res.statusCode}');
      return null;
    }
    return jsonDecode(body) as Map<String, dynamic>;
  } catch (e) {
    why.add('v$version error ${e.toString().split('\n').first}');
    return null;
  } finally {
    c.close(force: true);
  }
}

/// The real audio-only file (M4A). Returned only if a test shows that the
/// start, the middle and the end of it can all be read; otherwise null.
Future<SheetChoice?> _realAudio(String videoId, List<String> why) async {
  for (final version in ['1.65.10', '1.62.27']) {
    try {
      var j = await _player(videoId, version, null, why);
      if (j == null) continue;
      var st = '${j['playabilityStatus']?['status']}';
      if (st != 'OK') {
        // sign-in asked: ask again with the visitor id from this answer
        final visitor = j['responseContext']?['visitorData'];
        if (visitor is String && visitor.isNotEmpty) {
          final j2 = await _player(videoId, version, visitor, why);
          if (j2 != null) {
            j = j2;
            st = '${j['playabilityStatus']?['status']}';
          }
        }
      }
      final fmts = ((j['streamingData']?['adaptiveFormats']) as List?) ?? const [];
      final ua = _vrUa(version);
      Map<String, dynamic>? best;
      var withUrl = 0;
      for (final f in fmts.whereType<Map<String, dynamic>>()) {
        final mime = (f['mimeType'] as String?) ?? '';
        if (!mime.startsWith('audio/mp4') || f['url'] is! String) continue;
        withUrl++;
        if (best == null ||
            ((f['bitrate'] as num?) ?? 0) > ((best['bitrate'] as num?) ?? 0)) {
          best = f;
        }
      }
      why.add('v$version $st links $withUrl/${fmts.length}');
      if (best == null) continue;
      final url = best['url'] as String;
      final size = int.tryParse('${best['contentLength']}') ?? 0;
      if (size < 100000) continue;

      // the test: start, middle and end must all be readable
      const probe = 200000;
      bool passed(List<(int, int)> r) {
        for (final x in r) {
          if (!(x.$1 == 200 || x.$1 == 206) || x.$2 < probe ~/ 2) return false;
        }
        return true;
      }

      String show(List<(int, int)> r) =>
          r.map((x) => '${x.$1}/${x.$2 ~/ 1000}k').join(' ');

      // the same link without its "n" part (the speed-limit code that needs
      // YouTube's own script to be worked out)
      final plainUri = Uri.parse(url);
      final noN = plainUri.replace(queryParameters: {
        for (final e in plainUri.queryParameters.entries)
          if (e.key != 'n') e.key: e.value,
      }).toString();

      Future<List<(int, int)>> run(bool prm, String u) => Future.wait([
            _readRange(u, ua, 0, probe, byParam: prm),
            _readRange(u, ua, size ~/ 2, probe, byParam: prm),
            _readRange(u, ua, size - probe, probe, byParam: prm),
          ]);

      var byParam = false;
      var useUrl = url;
      final viaHeader = await run(false, url);
      why.add('header ${show(viaHeader)}');
      if (!passed(viaHeader)) {
        final viaParam = await run(true, url);
        why.add('param ${show(viaParam)}');
        if (passed(viaParam)) {
          byParam = true;
        } else if (noN != url) {
          final h2 = await run(false, noN);
          why.add('no-n header ${show(h2)}');
          if (passed(h2)) {
            useUrl = noN;
          } else {
            final p2 = await run(true, noN);
            why.add('no-n param ${show(p2)}');
            if (!passed(p2)) continue;
            useUrl = noN;
            byParam = true;
          }
        } else {
          continue;
        }
      }
      return SheetChoice(
        label: 'Audio',
        note: 'M4A',
        url: useUrl,
        bytes: size,
        ext: 'm4a',
        mime: 'audio/mp4',
        audio: true,
        headers: {'User-Agent': ua, if (byParam) kRangeParamKey: '1'},
        ranged: true,
      );
    } catch (e) {
      why.add('error ${e.toString().split('\n').first}');
    }
  }
  return null;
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
