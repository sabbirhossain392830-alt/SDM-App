import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'download_manager.dart' show kRangeParamKey;
import 'hls.dart';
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
  for (final clients in attempts) {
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

// ---------------------------------------------------------------------------
// Direct way: the app asks YouTube's player itself (as the phone apps do) and
// TESTS the links before offering them. Used when the package finds nothing,
// and to replace its list with tested links when they are found.

class _Cli {
  final String clientName, id, version, ua;
  final Map<String, Object> extra;
  const _Cli(this.clientName, this.id, this.version, this.ua, this.extra);
}

const _clients = <_Cli>[
  _Cli(
    'ANDROID_VR',
    '28',
    '1.65.10',
    'com.google.android.apps.youtube.vr.oculus/1.65.10 '
        '(Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
    {
      'deviceMake': 'Oculus',
      'deviceModel': 'Quest 3',
      'osName': 'Android',
      'osVersion': '12L',
      'androidSdkVersion': 32,
    },
  ),
  // the Android app without its SDK number (no sign-in token is asked for)
  _Cli(
    'ANDROID',
    '3',
    '20.10.38',
    'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip',
    {'osName': 'Android', 'osVersion': '11'},
  ),
];

class _Direct {
  final List<SheetChoice> videos;
  final SheetChoice? audio;
  final List<String> why;
  const _Direct(this.videos, this.audio, this.why);
}

/// Reads up to [len] bytes from [from]: (HTTP status or -1, bytes read).
Future<(int, int)> _readRange(String url, String ua, int from, int len,
    {bool byParam = false}) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    var target = Uri.parse(url);
    if (byParam) {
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

Future<Map<String, dynamic>?> _player(
    String videoId, _Cli cli, String? visitor, List<String> why) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await c
        .postUrl(Uri.parse(
            'https://www.youtube.com/youtubei/v1/player?prettyPrint=false'))
        .timeout(const Duration(seconds: 10));
    req.headers
      ..set('Content-Type', 'application/json')
      ..set('User-Agent', cli.ua)
      ..set('X-YouTube-Client-Name', cli.id)
      ..set('X-YouTube-Client-Version', cli.version);
    if (visitor != null) req.headers.set('X-Goog-Visitor-Id', visitor);
    req.add(utf8.encode(jsonEncode({
      'context': {
        'client': {
          'clientName': cli.clientName,
          'clientVersion': cli.version,
          ...cli.extra,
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
      why.add('${cli.clientName} player ${res.statusCode}');
      return null;
    }
    return jsonDecode(body) as Map<String, dynamic>;
  } catch (e) {
    why.add('${cli.clientName} error ${e.toString().split('\n').first}');
    return null;
  } finally {
    c.close(force: true);
  }
}

int _sizeOf(Map<String, dynamic> f, String url) {
  final a = int.tryParse('${f['contentLength']}');
  if (a != null && a > 0) return a;
  return int.tryParse(Uri.parse(url).queryParameters['clen'] ?? '') ?? 0;
}

/// One plain request from the start (no Range), read for [need] bytes and
/// then stopped. Some links work only when read from the start in one go.
Future<bool> _readPlain(String url, String ua, int need) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await c.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 10));
    req.headers.set('User-Agent', ua);
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return false;
    var n = 0;
    await for (final part in res.timeout(const Duration(seconds: 25))) {
      n += part.length;
      if (n >= need) return true;
    }
    return n >= need;
  } catch (_) {
    return false;
  } finally {
    c.close(force: true);
  }
}

/// 0 = pieces by Range header, 1 = pieces by range in the link,
/// 2 = one plain request from the start; null = nothing works.
Future<int?> _testFile(String url, String ua, int size) async {
  const probe = 200000;
  if (size < probe * 2) return null;
  bool good(List<(int, int)> r) => r.every(
      (x) => (x.$1 == 200 || x.$1 == 206) && x.$2 >= probe ~/ 2);
  Future<List<(int, int)>> run(bool prm) => Future.wait([
        _readRange(url, ua, 0, probe, byParam: prm),
        _readRange(url, ua, size ~/ 2, probe, byParam: prm),
        _readRange(url, ua, size - probe, probe, byParam: prm),
      ]);
  if (good(await run(false))) return 0;
  if (good(await run(true))) return 1;
  // YouTube may refuse pieces from the middle but give the file when it is
  // read in one go from the start: read more than a minute's worth
  final need = size * 9 ~/ 10 < 3500000 ? size * 9 ~/ 10 : 3500000;
  if (await _readPlain(url, ua, need)) return 2;
  return null;
}

Future<_Direct> _tryClient(String videoId, _Cli cli) async {
  final why = <String>[];
  final videos = <SheetChoice>[];
  SheetChoice? audio;
  try {
    var j = await _player(videoId, cli, null, why);
    if (j == null) return _Direct(videos, audio, why);
    var st = '${j['playabilityStatus']?['status']}';
    if (st != 'OK') {
      // sign-in asked: ask again with the visitor id from this answer
      final visitor = j['responseContext']?['visitorData'];
      if (visitor is String && visitor.isNotEmpty) {
        final j2 = await _player(videoId, cli, visitor, why);
        if (j2 != null) {
          j = j2;
          st = '${j['playabilityStatus']?['status']}';
        }
      }
    }
    final sd = j['streamingData'];
    final muxed = ((sd?['formats']) as List?)?.whereType<Map<String, dynamic>>().toList() ?? const [];
    final adaptive = ((sd?['adaptiveFormats']) as List?)?.whereType<Map<String, dynamic>>().toList() ?? const [];
    why.add('${cli.clientName} $st muxed ${muxed.where((f) => f['url'] is String).length}/${muxed.length} '
        'adaptive ${adaptive.length}');

    // picture + sound in one file: best first
    final cands = muxed
        .where((f) => f['url'] is String && ((f['mimeType'] as String?) ?? '').startsWith('video/mp4'))
        .toList()
      ..sort((a, b) => ((b['height'] as num?) ?? 0).compareTo((a['height'] as num?) ?? 0));
    final seen = <int>{};
    for (final f in cands) {
      final h = ((f['height'] as num?) ?? 0).toInt();
      if (!seen.add(h)) continue;
      final url = f['url'] as String;
      final size = _sizeOf(f, url);
      final prm = await _testFile(url, cli.ua, size);
      why.add('${h}p test ${prm == null ? 'fail' : 'ok$prm'}');
      if (prm == null) continue;
      videos.add(SheetChoice(
        label: h > 0 ? '${h}p' : 'Video',
        note: 'MP4',
        url: url,
        bytes: size,
        ext: 'mp4',
        mime: 'video/mp4',
        headers: {'User-Agent': cli.ua, if (prm == 1) kRangeParamKey: '1'},
        ranged: prm != 2,
      ));
    }

    // sound only
    Map<String, dynamic>? best;
    for (final f in adaptive) {
      final mime = (f['mimeType'] as String?) ?? '';
      if (!mime.startsWith('audio/mp4') || f['url'] is! String) continue;
      if (best == null ||
          ((f['bitrate'] as num?) ?? 0) > ((best['bitrate'] as num?) ?? 0)) {
        best = f;
      }
    }
    if (best != null) {
      final url = best['url'] as String;
      final size = _sizeOf(best, url);
      final prm = await _testFile(url, cli.ua, size);
      why.add('audio test ${prm == null ? 'fail' : 'ok$prm'}');
      if (prm != null) {
        audio = SheetChoice(
          label: 'Audio',
          note: 'M4A',
          url: url,
          bytes: size,
          ext: 'm4a',
          mime: 'audio/mp4',
          audio: true,
          headers: {'User-Agent': cli.ua, if (prm == 1) kRangeParamKey: '1'},
          ranged: prm != 2,
        );
      }
    }
  } catch (e) {
    why.add('${cli.clientName} error ${e.toString().split('\n').first}');
  }
  return _Direct(videos, audio, why);
}

/// All clients at the same time; the first one (in list order) with a tested
/// result wins, for the video list and for the audio separately.
Future<_Direct> _direct(String videoId) async {
  final r = await Future.wait(_clients.map((c) => _tryClient(videoId, c)));
  final why = [for (final x in r) ...x.why];
  List<SheetChoice> videos = const [];
  SheetChoice? audio;
  for (final x in r) {
    if (videos.isEmpty && x.videos.isNotEmpty) videos = x.videos;
    audio ??= x.audio;
  }
  return _Direct(videos, audio, why);
}

// ---------------------------------------------------------------------------
// HLS way: the "visionOS" player of YouTube gives a playlist of small pieces
// (HLS) that needs no sign-in token. The app already knows how to join the
// pieces into one file. Every choice is tested (playlist + first piece).

const _safariUa = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';

const _visionClient = _Cli(
  'VISIONOS',
  '101',
  '1.02',
  _safariUa,
  {
    'deviceMake': 'Apple',
    'deviceModel': 'RealityDevice17,1',
    'osName': 'visionOS',
    'osVersion': '26.5.23O471',
  },
);

Future<String?> _getText(String url, String ua) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await c.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 10));
    req.headers.set('User-Agent', ua);
    final res = await req.close().timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) return null;
    return await res
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .join()
        .timeout(const Duration(seconds: 12));
  } catch (_) {
    return null;
  } finally {
    c.close(force: true);
  }
}

/// Reads the media playlist of one choice and reads its first piece. Gives
/// (is it fMP4, estimated size) or null if it cannot be used.
Future<(bool, int)?> _checkMedia(Uri url, int bandwidth, List<String> why,
    String label) async {
  final text = await _getText(url.toString(), _safariUa);
  if (text == null) {
    why.add('$label playlist fail');
    return null;
  }
  final m = parseMedia(text, url);
  if (m.encrypted || m.live || m.segments.isEmpty) {
    why.add('$label ${m.encrypted ? 'encrypted' : m.live ? 'live' : 'empty'}');
    return null;
  }
  final r = await _readRange(m.segments.first.toString(), _safariUa, 0, 100000);
  if (!(r.$1 == 200 || r.$1 == 206) || r.$2 < 1000) {
    why.add('$label piece ${r.$1}');
    return null;
  }
  final size = bandwidth > 0 && m.seconds > 0 ? (bandwidth * m.seconds / 8).round() : -1;
  return (m.init != null, size);
}

Future<_Direct> _hls(String videoId) async {
  final why = <String>[];
  final videos = <SheetChoice>[];
  SheetChoice? audio;
  try {
    var j = await _player(videoId, _visionClient, null, why);
    if (j == null) return _Direct(videos, audio, why);
    var st = '${j['playabilityStatus']?['status']}';
    var hlsUrl = j['streamingData']?['hlsManifestUrl'];
    if (hlsUrl is! String) {
      final visitor = j['responseContext']?['visitorData'];
      if (visitor is String && visitor.isNotEmpty) {
        final j2 = await _player(videoId, _visionClient, visitor, why);
        if (j2 != null) {
          j = j2;
          st = '${j['playabilityStatus']?['status']}';
          hlsUrl = j['streamingData']?['hlsManifestUrl'];
        }
      }
    }
    why.add('VISIONOS $st hls ${hlsUrl is String ? 'yes' : 'no'}');
    if (hlsUrl is! String) return _Direct(videos, audio, why);
    final text = await _getText(hlsUrl, _safariUa);
    if (text == null || !isMasterPlaylist(text)) {
      why.add('hls master fail');
      return _Direct(videos, audio, why);
    }
    final master = parseMaster(text, Uri.parse(hlsUrl));
    why.add('hls variants ${master.variants.length} audios ${master.audios.length} (default ${master.audios.where((a) => a.isDefault).length})');

    // picture + sound in one: one per height, H.264 first
    // sound-only renditions (also used to join with picture-only streams)
    final sound = <(Uri, int)>[
      for (final a in master.audios.where((a) => a.isDefault)) (a.url, a.bandwidth),
      for (final a in master.audios.where((a) => !a.isDefault)) (a.url, a.bandwidth),
      for (final v in master.variants)
        if (v.height == 0 && v.codecs.toLowerCase().startsWith('mp4a'))
          (v.url, v.bandwidth),
    ];
    // the sound that belongs to a picture-only stream: from its own group,
    // the original language (DEFAULT=YES) first, never a dubbed one by chance
    Uri soundFor(HlsVariant v) {
      final own = master.audios.where((a) => a.group == v.audioGroup).toList();
      final pool = own.isNotEmpty ? own : master.audios;
      if (pool.isEmpty) return sound.first.$1;
      return (pool.where((a) => a.isDefault).firstOrNull ?? pool.first).url;
    }
    // the sound is checked at the same time as the pictures
    final audioCkF = sound.isNotEmpty
        ? _checkMedia(sound.first.$1, sound.first.$2, why, 'audio')
        : Future<(bool, int)?>.value(null);
    final byHeight = <int, HlsVariant>{};
    for (final v in master.variants) {
      if (v.height < 144) continue;
      final c = v.codecs.toLowerCase();
      if (v.separateAudio) {
        // picture only: joined with the sound later, needs H.264
        if (sound.isEmpty || !c.contains('avc1')) continue;
        // surround / other sound formats cannot be put in an mp4 here
        if (RegExp(r'ec-3|ac-3|opus|flac').hasMatch(c)) continue;
      } else if (c.isNotEmpty && !c.contains('mp4a')) {
        continue;
      }
      final cur = byHeight[v.height];
      final isAvc = c.isEmpty || c.contains('avc1');
      final curAvc = cur == null || cur.codecs.isEmpty || cur.codecs.toLowerCase().contains('avc1');
      final hasAac = c.contains('mp4a');
      final curAac = cur != null && cur.codecs.toLowerCase().contains('mp4a');
      if (cur == null || (isAvc && !curAvc) || (isAvc == curAvc && hasAac && !curAac)) {
        byHeight[v.height] = v;
      }
    }
    final heights = byHeight.keys.toList()..sort((a, b) => b.compareTo(a));
    final checks = await Future.wait([
      for (final h in heights.take(5))
        _checkMedia(byHeight[h]!.url, byHeight[h]!.bandwidth, why, '${h}p'),
    ]);
    for (var i = 0; i < checks.length; i++) {
      final ck = checks[i];
      if (ck == null) continue;
      final h = heights[i];
      final v = byHeight[h]!;
      final join = v.separateAudio;
      videos.add(SheetChoice(
        label: '${h}p',
        note: join || ck.$1 ? 'MP4' : 'TS',
        url: v.url.toString(),
        bytes: ck.$2 > 0 && join && sound.first.$2 > 0
            ? ck.$2 + (sound.first.$2 * ck.$2 / (v.bandwidth > 0 ? v.bandwidth : 1)).round()
            : ck.$2,
        ext: join || ck.$1 ? 'mp4' : 'ts',
        mime: join || ck.$1 ? 'video/mp4' : 'video/mp2t',
        headers: {'User-Agent': _safariUa},
        hls: true,
        audioUrl: join ? soundFor(v).toString() : null,
      ));
    }

    // sound only
    if (sound.isNotEmpty) {
      final ck = await audioCkF;
      if (ck != null) {
        audio = SheetChoice(
          label: 'Audio',
          note: ck.$1 ? 'M4A' : 'AAC',
          url: sound.first.$1.toString(),
          bytes: ck.$2,
          ext: ck.$1 ? 'm4a' : 'aac',
          mime: 'audio/mp4',
          audio: true,
          headers: {'User-Agent': _safariUa},
          hls: true,
        );
      }
    }
    why.add('hls ok ${videos.length}v ${audio != null ? 1 : 0}a');
  } catch (e) {
    why.add('hls error ${e.toString().split('\n').first}');
  }
  return _Direct(videos, audio, why);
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
    final infoF = yt
        .videos
        .get(id)
        .then<Video?>((v) => v)
        .catchError((_) => null)
        .timeout(const Duration(seconds: 4), onTimeout: () => null);
    final altF = _oembed(link); // quick title, in case the page is slow
    final hlsF = _hls(id.value); // piece-by-piece playlist, never throws
    final viaHls = await hlsF;
    if (viaHls.videos.isNotEmpty || viaHls.audio != null) {
      // fast path: the playlist worked, nothing else is waited for
      final video = await infoF;
      final alt = video == null ? await altF : null;
      return SheetData(
        title: video?.title ?? alt?.title ?? 'YouTube video',
        byline: video != null
            ? [video.author, _fmtDuration(video.duration), if (inList) 'only this video']
                .where((e) => e.isNotEmpty)
                .join('  ·  ')
            : (alt?.author ?? ''),
        thumbnail: _previewThumb(link),
        videos: viaHls.videos,
        audios: [if (viaHls.audio != null) viaHls.audio!],
        note: viaHls.videos.isEmpty
            ? 'Video check: ${viaHls.why.join(' | ')}'
            : '',
      );
    }
    // the playlist gave nothing: the older ways, one after the other
    final directF = _direct(id.value); // tested links, never throws
    var muxedAll = <MuxedStreamInfo>[];
    Object? pkgError;
    final first = await directF;
    if (first.videos.isEmpty && viaHls.videos.isEmpty && viaHls.audio == null) {
      try {
        muxedAll = await _muxed(yt, id);
      } catch (e) {
        pkgError = e;
      }
    }
    final video = await infoF;
    final alt = video == null ? await altF : null;

    if (muxedAll.isEmpty) {
      // the package found nothing: use the tested direct links
      final d = await directF;
      final vids = d.videos.isNotEmpty ? d.videos : viaHls.videos;
      final aud = d.audio ?? viaHls.audio;
      if (vids.isEmpty && aud == null) {
        throw SheetError('YouTube gave no downloadable file for this video '
            'right now. YouTube changes its rules often; try again later.\n\n'
            'Details: ${[...d.why, ...viaHls.why, if (pkgError != null) 'package: ${pkgError.toString().split('\n').first}'].join(' | ')}');
      }
      return SheetData(
        title: video?.title ?? alt?.title ?? 'YouTube video',
        byline: video != null
            ? [video.author, _fmtDuration(video.duration), if (inList) 'only this video']
                .where((e) => e.isNotEmpty)
                .join('  ·  ')
            : (alt?.author ?? ''),
        thumbnail: _previewThumb(link),
        videos: vids,
        audios: [if (aud != null) aud],
        note: vids.isEmpty
            ? 'Video check: ${[...d.why, ...viaHls.why].join(' | ')}'
            : '',
      );
    }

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
    // in the background: the same list from tested links (and the real audio
    // file when YouTube gives it); it replaces the list only if it has video
    final upgrade = directF.then<SheetData?>((d) {
      if (d.videos.isEmpty && d.audio == null) return null;
      return SheetData(
        title: base.title,
        byline: base.byline,
        thumbnail: base.thumbnail,
        videos: d.videos.isNotEmpty ? d.videos : base.videos,
        audios: d.audio != null ? [d.audio!] : base.audios,
      );
    });
    return SheetData(
      title: base.title,
      byline: base.byline,
      thumbnail: base.thumbnail,
      videos: base.videos,
      audios: base.audios,
      upgrade: upgrade,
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
