import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'download_manager.dart';
import 'models.dart';
import 'sheet_style.dart';

/// True for a YouTube page link (youtube.com, youtu.be, ...).
bool isYoutubeLink(String url) {
  final host = (Uri.tryParse(url)?.host ?? '').toLowerCase();
  const hosts = ['youtube.com', 'youtu.be', 'youtube-nocookie.com'];
  return hosts.any((h) => host == h || host.endsWith('.$h'));
}

enum _Kind { muxed, audio, videoOnly }

/// One thing the person can download.
class _Choice {
  final _Kind kind;
  final String label; // "720p - MP4"
  final Uri url;
  final int bytes; // -1 = unknown
  final String ext; // file extension without the dot
  final String mime;
  final int rank; // bigger = better (used for sorting)
  final Map<String, String>? headers; // what the test showed YouTube accepts
  const _Choice({
    required this.kind,
    required this.label,
    required this.url,
    required this.bytes,
    required this.ext,
    required this.mime,
    required this.rank,
    this.headers,
    this.plain = false,
  });

  /// true = one plain file (video with sound); false = a separate stream
  final bool plain;
}

/// How a separate audio / picture stream can be downloaded (found by testing).
class _Access {
  final Map<String, String> headers;
  const _Access(this.headers);
}

class _Fetched {
  final StreamManifest manifest;
  final _Access? access; // null = no way worked (or nothing to test)
  final String diag; // short test report, shown only when nothing worked
  const _Fetched(this.manifest, this.access, this.diag);
}

class _Loaded {
  final String title;
  final String author;
  final String? duration;
  final String? thumbnail;
  final List<_Choice> muxed; // video + sound in one file
  final List<_Choice> audio; // sound only
  final List<_Choice> videoOnly; // picture only (no sound), higher quality
  final String diag;
  const _Loaded({
    required this.title,
    required this.author,
    required this.duration,
    required this.thumbnail,
    required this.muxed,
    required this.audio,
    required this.videoOnly,
    this.diag = '',
  });

  bool get isEmpty => muxed.isEmpty && audio.isEmpty && videoOnly.isEmpty;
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

String _quality(Object stream) {
  try {
    final q = (stream as dynamic).videoQualityLabel;
    if (q is String && q.isNotEmpty) return q;
  } catch (_) {}
  final h = _height(stream);
  return h > 0 ? '${h}p' : 'Video';
}

int _kbps(Object stream) {
  try {
    final k = (stream as dynamic).bitrate.kiloBitsPerSecond;
    if (k is num && k > 0) return k.round();
  } catch (_) {}
  return 0;
}

String _cleanTitle(String t) {
  final s = t.replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]'), '_').trim();
  return s.isEmpty ? 'youtube_video' : s;
}

String _fmtDuration(Duration? d) {
  if (d == null || d.inSeconds <= 0) return '';
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '${d.inMinutes}:$s';
}

/// Gets the list of streams. YouTube blocks some request types at times, so
/// if the normal way fails or comes back empty, other "clients" are tried one
/// by one before giving up.
///
/// For the separate audio / picture streams the app also TESTS a link (a tiny
/// request) with a few ways of asking, and keeps the way YouTube accepts. A
/// client whose links are all refused is skipped.
Future<_Fetched> _fetch(YoutubeExplode yt, VideoId id) async {
  final attempts = <(String, List<YoutubeApiClient>?)>[
    ('auto', null), // the package's own default choice
    ('androidVr', [YoutubeApiClient.androidVr]),
    ('tv', [YoutubeApiClient.tv]),
    ('safari', [YoutubeApiClient.safari]),
    ('android', [YoutubeApiClient.android]),
    ('ios', [YoutubeApiClient.ios]),
  ];
  Object? lastError;
  _Fetched? fallback; // streams exist but no tested way worked
  final report = StringBuffer();
  for (final a in attempts) {
    try {
      final clients = a.$2;
      final m = clients == null
          ? await yt.videos.streams.getManifest(id)
          : await yt.videos.streams.getManifest(id, ytClients: clients);
      if (m.streams.isEmpty) continue;

      // a separate stream to test with (the muxed ones already work)
      final audio = m.audioOnly.toList();
      final pics = m.videoOnly.toList();
      final Uri? testUrl = audio.isNotEmpty
          ? audio.first.url
          : (pics.isNotEmpty ? pics.first.url : null);
      if (testUrl == null) return _Fetched(m, null, '');
      final testSize = audio.isNotEmpty
          ? audio.first.size.totalBytes
          : pics.first.size.totalBytes;

      final r = await _findAccess(testUrl, testSize);
      report.write('${a.$1}: ${r.$2}  ');
      if (r.$1 != null) return _Fetched(m, r.$1, '');
      fallback ??= _Fetched(m, null, '');
    } catch (e) {
      lastError = e;
      report.write('${a.$1}: error  ');
    }
  }
  if (fallback != null) {
    return _Fetched(fallback.manifest, null, report.toString().trim());
  }
  throw lastError ?? StateError('No streams were returned for this video.');
}

const _genericUa = 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

/// Asks for a small piece (up to 256 KB) starting at [from] and gives back the
/// HTTP status (-1 = failed). The piece is read completely, because YouTube
/// sometimes accepts the start of a file but refuses the rest.
Future<int> _probe(
    Uri url, Map<String, String> headers, bool byParam, int from) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final to = from + 262143;
    final u = byParam
        ? url.replace(
            queryParameters: {...url.queryParameters, 'range': '$from-$to'})
        : url;
    final req = await c.getUrl(u).timeout(const Duration(seconds: 10));
    headers.forEach(req.headers.set);
    if (!byParam) req.headers.set('Range', 'bytes=$from-$to');
    final res = await req.close().timeout(const Duration(seconds: 10));
    await res.drain<void>().timeout(const Duration(seconds: 15));
    return res.statusCode;
  } catch (_) {
    return -1;
  } finally {
    c.close(force: true);
  }
}

/// Tries 4 ways of asking (matching UA / generic UA, each with a Range header
/// or a range in the link). A way counts only if BOTH the start and the middle
/// of the file can be read. Gives the first that works, and a short report.
Future<(_Access?, String)> _findAccess(Uri url, int size) async {
  final matching = _headersFor(url);
  final combos = <(Map<String, String>, bool)>[
    if (matching != null) (matching, false),
    ({'User-Agent': _genericUa}, false),
    if (matching != null) (matching, true),
    ({'User-Agent': _genericUa}, true),
  ];
  final mid = size > 1000000 ? size ~/ 2 : (size > 4 ? size ~/ 2 : 0);
  final starts = await Future.wait(
      [for (final c in combos) _probe(url, c.$1, c.$2, 0)]);
  final middles = await Future.wait(
      [for (final c in combos) _probe(url, c.$1, c.$2, mid)]);
  bool ok(int s) => s == 200 || s == 206;
  final report = [
    for (var i = 0; i < combos.length; i++) '${starts[i]}+${middles[i]}'
  ].join('/');
  for (var i = 0; i < combos.length; i++) {
    if (ok(starts[i]) && ok(middles[i])) {
      final h = Map<String, String>.of(combos[i].$1);
      if (combos[i].$2) h[kRangeParamKey] = '1';
      return (_Access(h), report);
    }
  }
  return (null, report);
}

Future<_Loaded> _load(String link) async {
  final yt = YoutubeExplode();
  try {
    final video = await yt.videos.get(link);
    final fetched = await _fetch(yt, video.id);
    final manifest = fetched.manifest;
    final access = fetched.access;

    // 1) Video WITH sound (one file, works everywhere).
    final muxedAll = manifest.muxed.toList()
      ..sort((a, b) {
        final c = _height(b).compareTo(_height(a));
        return c != 0 ? c : b.size.totalBytes.compareTo(a.size.totalBytes);
      });
    final muxed = <_Choice>[];
    final seenM = <String>{};
    for (final s in muxedAll) {
      final ext = s.container.name.toLowerCase();
      final label = '${_quality(s)} - ${ext.toUpperCase()}';
      if (!seenM.add(label)) continue;
      muxed.add(_Choice(
        plain: true,
        kind: _Kind.muxed,
        label: label,
        url: s.url,
        bytes: s.size.totalBytes,
        ext: ext,
        mime: 'video/$ext',
        rank: _height(s),
      ));
    }

    // 2) Audio only: best file of each container type, best first.
    final audioAll = manifest.audioOnly.toList()
      ..sort((a, b) => b.size.totalBytes.compareTo(a.size.totalBytes));
    final audio = <_Choice>[];
    final seenA = <String>{};
    for (final s in audioAll) {
      final c = s.container.name.toLowerCase();
      if (!seenA.add(c)) continue;
      // an MP4 container holding only sound is an .m4a file
      final ext = c == 'mp4' ? 'm4a' : c;
      final kb = _kbps(s);
      audio.add(_Choice(
        kind: _Kind.audio,
        label: kb > 0
            ? 'Audio - ${ext.toUpperCase()} - ${kb}kbps'
            : 'Audio - ${ext.toUpperCase()}',
        url: s.url,
        bytes: s.size.totalBytes,
        ext: ext,
        mime: 'audio/$c',
        rank: kb,
        headers: access?.headers,
      ));
    }

    // 3) Picture only: higher quality (1080p and more) but WITHOUT sound.
    final voAll = manifest.videoOnly.toList()
      ..sort((a, b) {
        final c = _height(b).compareTo(_height(a));
        return c != 0 ? c : b.size.totalBytes.compareTo(a.size.totalBytes);
      });
    final videoOnly = <_Choice>[];
    final seenV = <String>{};
    final bestMuxed = muxed.isEmpty ? 0 : muxed.first.rank;
    for (final s in voAll) {
      // only show the ones that are better than what already has sound
      if (_height(s) <= bestMuxed) continue;
      final ext = s.container.name.toLowerCase();
      final label = '${_quality(s)} - ${ext.toUpperCase()}';
      if (!seenV.add(label)) continue;
      videoOnly.add(_Choice(
        kind: _Kind.videoOnly,
        label: label,
        url: s.url,
        bytes: s.size.totalBytes,
        ext: ext,
        mime: 'video/$ext',
        rank: _height(s),
        headers: access?.headers,
      ));
    }

    // If YouTube refuses the separate audio / picture streams (every tested
    // way failed), they cannot be downloaded: hide them, and offer the sound
    // of the smallest video-with-sound file instead (that kind always works).
    if (access == null && (audio.isNotEmpty || videoOnly.isNotEmpty)) {
      audio.clear();
      videoOnly.clear();
      final small = muxed.where((c) => c.bytes > 0).toList()
        ..sort((a, b) => a.bytes.compareTo(b.bytes));
      if (small.isNotEmpty) {
        final s = small.first;
        audio.add(_Choice(
          kind: _Kind.audio,
          label: 'Audio - M4A',
          url: s.url,
          bytes: s.bytes,
          ext: 'm4a',
          mime: 'audio/mp4',
          rank: 0,
          plain: true,
        ));
      }
    }

    String? thumb;
    try {
      thumb = video.thumbnails.mediumResUrl;
    } catch (_) {}

    return _Loaded(
      title: video.title,
      author: video.author,
      duration: _fmtDuration(video.duration),
      thumbnail: thumb,
      muxed: muxed,
      audio: audio,
      videoOnly: videoOnly,
      diag: fetched.diag,
    );
  } finally {
    yt.close();
  }
}

/// YouTube checks that the "browser name" (User-Agent) of a download matches
/// the player type that made the link; the link says which one in its `c=`
/// part. Separate audio / picture streams are refused (403) otherwise.
Map<String, String>? _headersFor(Uri url) {
  final c = (url.queryParameters['c'] ?? '').toUpperCase();
  String? ua;
  if (c == 'IOS') {
    ua = 'com.google.ios.youtube/20.10.4 '
        '(iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
  } else if (c == 'ANDROID_VR') {
    ua = 'com.google.android.apps.youtube.vr.oculus/1.62.27 '
        '(Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip';
  } else if (c.startsWith('ANDROID')) {
    ua = 'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip';
  } else if (c.startsWith('TVHTML5')) {
    ua = 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version';
  } else if (c.startsWith('WEB') || c.startsWith('MWEB')) {
    ua = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
        'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 '
        'Safari/605.1.15';
  }
  return ua == null ? null : {'User-Agent': ua};
}

/// A short, readable reason for a failure.
String _friendlyError(Object? e) {
  final t = (e ?? '').toString().toLowerCase();
  if (t.contains('socket') ||
      t.contains('failed host') ||
      t.contains('timeout') ||
      t.contains('network')) {
    return 'No internet connection, or it is too slow. Check it and try again.';
  }
  if (t.contains('unavailable') ||
      t.contains('private') ||
      t.contains('deleted')) {
    return 'This video is private, deleted or not available in your country.';
  }
  if (t.contains('age') || t.contains('sign in') || t.contains('login')) {
    return 'YouTube needs a sign-in to play this video (age limit or '
        'members only), so it cannot be downloaded.';
  }
  if (t.contains('live') || t.contains('stream')) {
    return 'This is a live stream or has no downloadable file right now. '
        'Try again after it ends.';
  }
  return 'Could not read this video. Check the link and try again.';
}

/// Bottom sheet: shows the video and what can be downloaded.
Future<void> showYoutubeSheet(BuildContext context, String link) {
  return showSdmSheet<void>(context, builder: (_) => _YoutubeSheet(link: link));
}

class _YoutubeSheet extends StatefulWidget {
  final String link;
  const _YoutubeSheet({required this.link});

  @override
  State<_YoutubeSheet> createState() => _YoutubeSheetState();
}

class _YoutubeSheetState extends State<_YoutubeSheet> {
  late Future<_Loaded> _future = _load(widget.link);

  void _retry() => setState(() => _future = _load(widget.link));

  Future<void> _pick(_Loaded data, _Choice c) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).pop();
    void say(String m) => messenger?.showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, content: Text(m)));
    final suffix = c.kind == _Kind.videoOnly ? ' (no sound)' : '';
    // Songs go to the phone's Music folder, videos to its Movies folder, so
    // the music app and the gallery list them.
    final dir = c.kind == _Kind.audio
        ? '/storage/emulated/0/Music/SDM'
        : '/storage/emulated/0/Movies/SDM';
    Future<void> add(String? folder) => DownloadManager.instance.addUrl(
          c.url.toString(),
          // only for the separate audio / picture streams; the one-file video
          // with sound already works and stays exactly as it was
          headers: c.plain ? null : (c.headers ?? _headersFor(c.url)),
          suggestedName: '${_cleanTitle(data.title)}$suffix.${c.ext}',
          dirPath: folder,
          // The stream link comes from the player API, so SDM does not probe
          // it again. YouTube serves the separate audio and picture streams
          // in byte-range pieces, so those are downloaded with ranges; a
          // plain single request for them is often refused.
          probe: ProbeResult(c.bytes > 0 ? c.bytes : -1,
              !c.plain && c.bytes > 0, null, c.mime),
        );
    try {
      try {
        await add(dir);
      } catch (_) {
        // that folder cannot be used (no storage permission): normal folder
        await add(null);
      }
      say('Download started');
    } catch (e) {
      say('$e');
    }
  }

  Widget _header(_Loaded d) {
    final sub = [
      if (d.author.isNotEmpty) d.author,
      if ((d.duration ?? '').isNotEmpty) d.duration!,
    ].join('  -  ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (d.thumbnail != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.network(
                d.thumbnail!,
                width: 112,
                height: 63,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    const SizedBox(width: 112, height: 63),
              ),
            ),
          if (d.thumbnail != null) const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  d.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                if (sub.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 2),
        child: Text(text,
            style: Theme.of(context)
                .textTheme
                .labelLarge
                ?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );

  Widget _tile(_Loaded d, _Choice c) => ListTile(
        dense: true,
        leading: Icon(c.kind == _Kind.audio
            ? Icons.music_note
            : c.kind == _Kind.videoOnly
                ? Icons.videocam_off_outlined
                : Icons.movie),
        title: Text(c.label),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(c.bytes > 0 ? formatBytes(c.bytes) : '',
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(width: 10),
            const Icon(Icons.download_rounded),
          ],
        ),
        onTap: () => _pick(d, c),
      );

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.8),
        child: FutureBuilder<_Loaded>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            if (snap.hasError || snap.data == null || snap.data!.isEmpty) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(snap.data != null && snap.data!.isEmpty
                        ? 'No downloadable file was found for this video.'
                        : _friendlyError(snap.error)),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: _retry,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Try again'),
                    ),
                  ],
                ),
              );
            }
            final d = snap.data!;
            return ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: 12),
              children: [
                _header(d),
                if (d.muxed.isNotEmpty) _section('Video'),
                for (final c in d.muxed) _tile(d, c),
                if (d.audio.isNotEmpty) _section('Audio'),
                for (final c in d.audio) _tile(d, c),
                if (d.videoOnly.isNotEmpty)
                  _section('HD video (no sound)'),
                for (final c in d.videoOnly) _tile(d, c),
              ],
            );
          },
        ),
      ),
    );
  }
}
