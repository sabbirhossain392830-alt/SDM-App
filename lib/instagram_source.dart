import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/material.dart';

import 'video_sheet.dart';

/// True for an Instagram reel / post / IGTV link.
bool isInstagramVideoLink(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return false;
  final host = u.host.toLowerCase();
  if (host == 'instagr.am') return true;
  if (!(host == 'instagram.com' || host.endsWith('.instagram.com'))) {
    return false;
  }
  final p = u.path.toLowerCase();
  return p.contains('/reel/') ||
      p.contains('/reels/') ||
      p.contains('/p/') ||
      p.contains('/tv/');
}

// Instagram shows the page details (video link, title, picture) to link
// preview bots, so the page is asked for like a preview bot would.
const _botUa = 'facebookexternalhit/1.1 '
    '(+http://www.facebook.com/externalhit_uafaq.php)';
const _phoneUa = 'Mozilla/5.0 (Linux; Android 13; Pixel 7) '
    'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';

Future<String> _getPage(String url, String ua) async {
  final c = io.HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req =
        await c.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 12));
    req.headers.set('User-Agent', ua);
    req.headers.set('Accept-Language', 'en-US,en;q=0.9');
    final res = await req.close().timeout(const Duration(seconds: 15));
    return await res
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .join()
        .timeout(const Duration(seconds: 25));
  } finally {
    c.close(force: true);
  }
}

String _unhtml(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#039;', "'")
    .replaceAll('&#39;', "'")
    .replaceAll('&#x27;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>');

String? _meta(String html, String prop) {
  final a = RegExp('<meta[^>]+(?:property|name)="$prop"[^>]+content="([^"]*)"')
      .firstMatch(html);
  final b = RegExp('<meta[^>]+content="([^"]*)"[^>]+(?:property|name)="$prop"')
      .firstMatch(html);
  final v = a?.group(1) ?? b?.group(1);
  return v == null ? null : _unhtml(v);
}

String _unjson(String raw) {
  try {
    return jsonDecode('"$raw"') as String;
  } catch (_) {
    return raw.replaceAll(r'\/', '/').replaceAll(r'&', '&');
  }
}

Future<SheetData> _load(String link) async {
  String? video, html;
  Object? lastError;
  for (final ua in [_botUa, _phoneUa]) {
    try {
      final page = await _getPage(link, ua);
      html = page;
      video = _meta(page, 'og:video:secure_url') ??
          _meta(page, 'og:video') ??
          _meta(page, 'og:video:url');
      if (video == null) {
        final m = RegExp(r'"video_url"\s*:\s*"([^"]+)"').firstMatch(page);
        if (m != null) video = _unjson(m.group(1)!);
      }
      if (video != null) break;
    } catch (e) {
      lastError = e;
    }
  }
  if (video == null) {
    if (html == null && lastError != null) throw lastError;
    throw StateError('Instagram did not give this video. It may be private, '
        'or Instagram needs a sign-in for it. Only public videos can be '
        'downloaded.');
  }
  final page = html ?? '';
  var title = _meta(page, 'og:title') ?? 'Instagram video';
  if (title.length > 80) title = title.substring(0, 80);
  final v = video;

  SheetChoice file(String label, {bool audio = false}) => SheetChoice(
        label: label,
        note: audio ? 'M4A' : 'MP4',
        url: v,
        bytes: -1,
        ext: audio ? 'm4a' : 'mp4',
        mime: audio ? 'audio/mp4' : 'video/mp4',
        audio: audio,
        headers: {'User-Agent': _phoneUa},
        known: false, // SDM tests the link itself
      );

  return SheetData(
    title: title,
    byline: '',
    thumbnail: _meta(page, 'og:image'),
    videos: [file('Video')],
    audios: [file('Audio', audio: true)],
  );
}

/// Bottom sheet for an Instagram video link.
Future<void> showInstagramSheet(BuildContext context, String link) {
  return showVideoSheet(
    context,
    source: 'Instagram',
    load: () => _load(link),
  );
}
