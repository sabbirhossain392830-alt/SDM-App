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
    return base;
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
