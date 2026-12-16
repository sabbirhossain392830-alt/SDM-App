import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/material.dart';

import 'video_sheet.dart';

/// True for a Facebook link that points at a video / reel (not a plain page).
bool isFacebookVideoLink(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return false;
  final host = u.host.toLowerCase();
  if (host == 'fb.watch' || host.endsWith('.fb.watch')) return true;
  final fb = host == 'facebook.com' ||
      host.endsWith('.facebook.com') ||
      host == 'fb.com' ||
      host.endsWith('.fb.com');
  if (!fb) return false;
  final p = u.path.toLowerCase();
  return p.contains('/videos/') ||
      p.startsWith('/watch') ||
      p.contains('/reel/') ||
      p.startsWith('/reel') ||
      p.startsWith('/share/v/') ||
      p.startsWith('/share/r/') ||
      p.startsWith('/video.php') ||
      u.queryParameters.containsKey('v');
}

const _desktopUa = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
    'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36';
const _mobileUa = 'Mozilla/5.0 (Linux; Android 13; Pixel 7) '
    'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';

Future<String> _getPage(String url, String ua) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 10);
  var hit = -1; // text length when both the file links and the quality list were seen
  try {
    final req = await c.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 12));
    req.headers.set('User-Agent', ua);
    req.headers.set('Accept',
        'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8');
    req.headers.set('Accept-Language', 'en-US,en;q=0.9');
    req.headers.set('Sec-Fetch-Mode', 'navigate');
    final res = await req.close().timeout(const Duration(seconds: 15));
    // read the page piece by piece and stop as soon as everything needed was
    // seen: the rest of a Facebook page is a megabyte of nothing useful
    final sb = StringBuffer();
    var len = 0;
    var sawSd = false, sawDash = false;
    await for (final chunk in res
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .timeout(const Duration(seconds: 25))) {
      sb.write(chunk);
      len += chunk.length;
      if (!sawSd &&
          (chunk.contains('browser_native_sd_url') || chunk.contains('sd_src'))) {
        sawSd = true;
        if (hit < 0 && sawDash) hit = len;
      }
      if (!sawDash && chunk.contains('dash_manifest')) {
        sawDash = true;
        if (hit < 0 && sawSd) hit = len;
      }
      if (hit >= 0 && len - hit > 90000) break;
      if (len > 4000000) break;
    }
    return sb.toString();
  } finally {
    c.close(force: true);
  }
}

String _unescapeJson(String raw) {
  try {
    return jsonDecode('"$raw"') as String;
  } catch (_) {
    return raw.replaceAll(r'\/', '/').replaceAll(r'%', '%').replaceAll('&amp;', '&');
  }
}

String _unescapeHtml(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#039;', "'")
    .replaceAll('&#39;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>');

String? _meta(String html, String prop) {
  final a = RegExp('<meta[^>]+property="$prop"[^>]+content="([^"]*)"')
      .firstMatch(html);
  final b = RegExp('<meta[^>]+content="([^"]*)"[^>]+property="$prop"')
      .firstMatch(html);
  final v = a?.group(1) ?? b?.group(1);
  return v == null ? null : _unescapeHtml(v);
}

/// Size of a file in bytes (-1 if unknown), from a 1-byte request.
Future<int> _size(String url, String ua) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await c.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 10));
    req.headers.set('User-Agent', ua);
    req.headers.set('Range', 'bytes=0-0');
    final res = await req.close().timeout(const Duration(seconds: 10));
    await res.drain<void>().timeout(const Duration(seconds: 10));
    final cr = res.headers.value('content-range'); // bytes 0-0/12345
    if (cr != null && cr.contains('/')) {
      final t = int.tryParse(cr.split('/').last.trim());
      if (t != null && t > 0) return t;
    }
    if (res.statusCode == 200 && res.contentLength > 1) return res.contentLength;
  } catch (_) {
  } finally {
    c.close(force: true);
  }
  return -1;
}

class _Rep {
  final String url;
  final int height;
  final int bandwidth;
  const _Rep(this.url, this.height, this.bandwidth);
}

/// Separate picture and sound files from the page's quality list (DASH).
/// Empty lists when the page has none: the plain HD / Normal files are used.
({List<_Rep> videos, List<_Rep> audios, double seconds}) _dash(String page) {
  final videos = <_Rep>[];
  final audios = <_Rep>[];
  var seconds = 0.0;
  try {
    final m = RegExp(r'"dash_manifest"\s*:\s*"((?:[^"\\]|\\.)*)"')
        .firstMatch(page);
    if (m == null) return (videos: videos, audios: audios, seconds: 0.0);
    final xml = _unescapeJson(m.group(1)!);
    final d = RegExp(r'mediaPresentationDuration="PT(?:(\d+)H)?(?:(\d+)M)?(?:([\d.]+)S)?"')
        .firstMatch(xml);
    if (d != null) {
      seconds = (int.tryParse(d.group(1) ?? '') ?? 0) * 3600.0 +
          (int.tryParse(d.group(2) ?? '') ?? 0) * 60.0 +
          (double.tryParse(d.group(3) ?? '') ?? 0);
    }
    for (final r in RegExp(r'<Representation\b([^>]*)>(.*?)</Representation>',
            dotAll: true)
        .allMatches(xml)) {
      final at = <String, String>{};
      for (final a in RegExp(r'([A-Za-z]+)="([^"]*)"').allMatches(r.group(1)!)) {
        at[a.group(1)!] = a.group(2)!;
      }
      final u = RegExp(r'<BaseURL>(.*?)</BaseURL>', dotAll: true)
          .firstMatch(r.group(2)!)
          ?.group(1);
      if (u == null) continue;
      final url = _unescapeHtml(u.trim());
      if (!url.startsWith('http')) continue;
      final codecs = (at['codecs'] ?? '').toLowerCase();
      final mime = (at['mimeType'] ?? '').toLowerCase();
      final bw = int.tryParse(at['bandwidth'] ?? '') ?? 0;
      final h = int.tryParse(at['height'] ?? '') ?? 0;
      if (mime.startsWith('audio') || codecs.startsWith('mp4a')) {
        if (codecs.isEmpty || codecs.contains('mp4a')) audios.add(_Rep(url, 0, bw));
      } else if (h > 0 && (codecs.isEmpty || codecs.contains('avc1'))) {
        videos.add(_Rep(url, h, bw)); // H.264 only: it can be joined here
      }
    }
  } catch (_) {}
  videos.sort((a, b) {
    final c = b.height.compareTo(a.height);
    return c != 0 ? c : b.bandwidth.compareTo(a.bandwidth);
  });
  audios.sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
  return (videos: videos, audios: audios, seconds: seconds);
}

final _urlKeys = RegExp(
    r'"?(browser_native_hd_url|browser_native_sd_url|playable_url_quality_hd|playable_url|hd_src_no_ratelimit|hd_src|sd_src_no_ratelimit|sd_src)"?\s*[:=]\s*"(https?:[^"]+)"');

Future<SheetData> _load(String link) async {
  // the public page, as a desktop browser and then as a phone browser
  final candidates = <(String, String)>[
    (link, _desktopUa),
    (link.replaceFirst(RegExp(r'//(www\.|web\.)?facebook\.com'), '//m.facebook.com'),
        _mobileUa),
    (link.replaceFirst(RegExp(r'//(www\.|web\.)?facebook\.com'), '//mbasic.facebook.com'),
        _mobileUa),
    (link, _mobileUa),
  ];
  String? sd, hd, html;
  Object? lastError;
  for (final c in candidates) {
    try {
      final page = await _getPage(c.$1, c.$2);
      html = page;
      for (final m in _urlKeys.allMatches(page)) {
        final key = m.group(1)!;
        final url = _unescapeJson(m.group(2)!);
        if (key.contains('hd')) {
          hd ??= url;
        } else {
          sd ??= url;
        }
      }
      if (hd == null && sd == null) {
        final og = _meta(page, 'og:video:secure_url') ??
            _meta(page, 'og:video:url') ??
            _meta(page, 'og:video');
        if (og != null && og.startsWith('http')) sd = og;
      }
      if (hd != null || sd != null) break;
    } catch (e) {
      lastError = e;
    }
  }
  if (hd == null && sd == null) {
    if (html == null && lastError != null) throw lastError;
    final h = html ?? '';
    if (h.contains('login_form') ||
        h.contains('/login/') ||
        h.contains('id="login')) {
      throw const SheetError('This Facebook video is private or needs a '
          'sign-in, so it cannot be downloaded. Only public videos work.');
    }
    throw const SheetError('No video file was found at this link. It may be a '
        'photo or text post, a private video, or Facebook changed its page.');
  }

  final page = html ?? '';
  final title = _meta(page, 'og:title') ??
      RegExp(r'<title[^>]*>([^<]*)</title>').firstMatch(page)?.group(1) ??
      'Facebook video';
  final thumb = _meta(page, 'og:image');

  final sizes = await Future.wait([
    if (hd != null) _size(hd, _desktopUa) else Future.value(-1),
    if (sd != null) _size(sd, _desktopUa) else Future.value(-1),
  ]);
  final hdSize = sizes[0], sdSize = sizes[1];
  final hdSame = hd != null && hd == sd;

  // real picture-only and sound-only files, when the page lists them
  final dash = _dash(page);
  final bestSound = dash.audios.isEmpty ? null : dash.audios.first;
  final byHeight = <int, _Rep>{};
  for (final v in dash.videos) {
    byHeight.putIfAbsent(v.height, () => v);
  }
  final highHeights = bestSound == null
      ? <int>[]
      : (byHeight.keys.where((h) => h >= 720).toList()..sort((a, b) => b.compareTo(a)));
  final soundSize = bestSound == null ? -1 : await _size(bestSound.url, _desktopUa);

  SheetChoice file(String label, String url, int bytes, {bool audio = false}) =>
      SheetChoice(
        label: label,
        note: audio ? 'M4A' : 'MP4',
        url: url,
        bytes: bytes,
        ext: audio ? 'm4a' : 'mp4',
        mime: audio ? 'audio/mp4' : 'video/mp4',
        audio: audio,
        headers: {'User-Agent': _desktopUa},
        known: false, // SDM tests the link itself
      );

  SheetChoice joined(int h) {
    final v = byHeight[h]!;
    final est = dash.seconds > 0 && v.bandwidth > 0
        ? ((v.bandwidth + bestSound!.bandwidth) * dash.seconds / 8).round()
        : -1;
    return SheetChoice(
      label: '${h}p',
      note: 'MP4',
      url: v.url,
      bytes: est,
      ext: 'mp4',
      mime: 'video/mp4',
      headers: {'User-Agent': _desktopUa},
      known: false,
      audioUrl: bestSound!.url,
    );
  }

  final videos = <SheetChoice>[
    for (final h in highHeights) joined(h),
    if (hd != null && !hdSame && highHeights.isEmpty) file('HD quality', hd, hdSize),
    if (sd != null) file('Normal quality', sd, sdSize),
    if (sd == null && hd != null) file('Video', hd, hdSize),
  ];
  final soundSource = sd ?? hd!;
  final audios = <SheetChoice>[
    if (bestSound != null)
      file('Audio', bestSound.url, soundSize, audio: true)
    else
      file('Audio', soundSource, sd != null ? sdSize : hdSize, audio: true),
  ];

  return SheetData(
    title: _unescapeHtml(title).trim(),
    byline: '',
    thumbnail: thumb,
    videos: videos,
    audios: audios,
  );
}

/// Bottom sheet for a Facebook video link.
Future<void> showFacebookSheet(BuildContext context, String link) {
  return showVideoSheet(
    context,
    source: 'Facebook',
    load: () => _load(link),
  );
}
