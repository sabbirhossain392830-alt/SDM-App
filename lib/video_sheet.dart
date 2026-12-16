import 'package:flutter/material.dart';

import 'download_manager.dart';
import 'models.dart';
import 'sheet_style.dart';

/// One thing that can be downloaded (a video quality, or the song).
class SheetChoice {
  final String label; // "High quality (720p)"
  final String note; // "MP4"
  final String url;
  final int bytes; // -1 = unknown
  final String ext; // file extension without the dot
  final String mime;
  final bool audio;
  final Map<String, String>? headers;

  /// true = size and type are already known, SDM does not test the link again.
  final bool known;

  /// true = the file is fetched in pieces (byte ranges).
  final bool ranged;

  /// true = [url] is an HLS (.m3u8) playlist; the app joins its pieces.
  final bool hls;

  /// HLS sound playlist to join with this picture-only [url] (made one mp4).
  final String? audioUrl;
  const SheetChoice({
    required this.label,
    this.note = '',
    required this.url,
    required this.bytes,
    required this.ext,
    required this.mime,
    this.audio = false,
    this.headers,
    this.known = true,
    this.ranged = false,
    this.hls = false,
    this.audioUrl,
  });
}

/// What a site gave back for one link.
class SheetData {
  final String title;
  final String byline; // channel / page name
  final String? thumbnail;
  final List<SheetChoice> videos;
  final List<SheetChoice> audios;

  /// A better list that may arrive later (it replaces the lists when it
  /// comes). Null, or an empty video list, means the first lists stay.
  final Future<SheetData?>? upgrade;

  /// Small print under the list (why something is not offered).
  final String note;
  const SheetData({
    required this.title,
    required this.byline,
    required this.thumbnail,
    required this.videos,
    required this.audios,
    this.upgrade,
    this.note = '',
  });

  bool get isEmpty => videos.isEmpty && audios.isEmpty;
}

String cleanFileName(String t, String fallback) {
  final s = t.replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]'), '_').trim();
  if (s.isEmpty) return fallback;
  return s.length > 100 ? s.substring(0, 100).trim() : s;
}

/// The "Download video as" popup shared by YouTube and Facebook.
/// [previewThumb] is shown at once, while [load] is still working.
Future<void> showVideoSheet(
  BuildContext context, {
  required String source,
  required Future<SheetData> Function() load,
  String? previewThumb,
}) {
  // a tap outside does not close it by mistake; the X button or a swipe do
  return showSdmSheet<void>(
    context,
    isDismissible: false,
    builder: (_) =>
        _VideoSheet(source: source, load: load, previewThumb: previewThumb),
  );
}

class _VideoSheet extends StatefulWidget {
  final String source;
  final Future<SheetData> Function() load;
  final String? previewThumb;
  const _VideoSheet(
      {required this.source, required this.load, this.previewThumb});

  @override
  State<_VideoSheet> createState() => _VideoSheetState();
}

class _VideoSheetState extends State<_VideoSheet> {
  late Future<SheetData> _future = _start();
  SheetChoice? _selected;
  List<SheetChoice> _videos = const [];
  List<SheetChoice> _audios = const [];
  String _note = '';

  Future<SheetData> _start() async {
    final d = await widget.load();
    if (mounted) {
      setState(() {
        _videos = d.videos;
        _audios = d.audios;
        _selected = d.videos.isNotEmpty
            ? d.videos.first
            : (d.audios.isNotEmpty ? d.audios.first : null);
        _note = d.note;
      });
    }
    d.upgrade?.then((u) {
      if (!mounted || u == null) return;
      if (u.videos.isEmpty) {
        if (u.note.isNotEmpty) setState(() => _note = u.note);
        return;
      }
      setState(() {
        final was = _selected;
        _videos = u.videos;
        if (u.audios.isNotEmpty) _audios = u.audios;
        SheetChoice? same;
        for (final c in [..._videos, ..._audios]) {
          if (was != null && c.label == was.label && c.audio == was.audio) {
            same = c;
          }
        }
        _selected = same ?? _videos.first;
      });
    }).catchError((_) {});
    return d;
  }

  void _retry() => setState(() {
        _selected = null;
        _videos = const [];
        _audios = const [];
        _note = '';
        _future = _start();
      });

  Future<void> _download(SheetData d) async {
    final c = _selected;
    if (c == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).pop();
    void say(String m) => messenger?.showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, content: Text(m)));
    // Songs go to the phone's Music folder, videos to Movies, so the music app
    // and the gallery list them.
    final dir = c.audio
        ? '/storage/emulated/0/Music/SDM'
        : '/storage/emulated/0/Movies/SDM';
    Future<void> add(String? folder) => DownloadManager.instance.addUrl(
          c.url,
          headers: c.headers,
          suggestedName:
              '${cleanFileName(d.title, '${widget.source.toLowerCase()}_video')}.${c.ext}',
          dirPath: folder,
          probe: c.hls
              ? const ProbeResult(
                  -1, true, null, 'application/vnd.apple.mpegurl',
                  hls: true)
              : c.known
              ? ProbeResult(c.bytes > 0 ? c.bytes : -1,
                  c.ranged && c.bytes > 0, null, c.mime)
              : null,
          thumbUrl: d.thumbnail,
          muxAudioUrl: c.audioUrl == null
              ? null
              : '${c.hls ? 'hls:' : 'raw:'}${c.audioUrl}',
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

  Widget _thumb(String? url) {
    final cs = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 112,
        height: 63,
        color: cs.surfaceContainerHighest,
        child: url == null
            ? Icon(Icons.movie_outlined, color: cs.onSurfaceVariant)
            : Image.network(url,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    Icon(Icons.movie_outlined, color: cs.onSurfaceVariant)),
      ),
    );
  }

  Widget _header(
      {String? title, String? sub, String? thumb, bool loading = true}) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _thumb(thumb),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null)
                  Text(title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleSmall)
                else if (loading) ...[
                  _bar(double.infinity),
                  const SizedBox(height: 8),
                  _bar(90),
                ],
                if (sub != null && sub.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.bodySmall),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bar(double w) => Container(
        width: w,
        height: 12,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(6),
        ),
      );

  Widget _section(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
        child: Text(text,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );

  Widget _row(SheetChoice c) {
    final cs = Theme.of(context).colorScheme;
    final on = identical(_selected, c);
    return InkWell(
      onTap: () => setState(() => _selected = c),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Row(
          children: [
            Icon(c.audio ? Icons.music_note_rounded : Icons.videocam_outlined,
                color: cs.onSurfaceVariant),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                c.note.isEmpty ? c.label : '${c.label}  ·  ${c.note}',
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
            if (c.bytes > 0)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Text(formatBytes(c.bytes),
                    style: Theme.of(context).textTheme.bodySmall),
              ),
            Icon(on ? Icons.radio_button_checked : Icons.radio_button_off,
                color: on ? cs.primary : cs.outline),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85),
        child: FutureBuilder<SheetData>(
          future: _future,
          builder: (context, snap) {
            final waiting = snap.connectionState != ConnectionState.done;
            final d = snap.data;
            final failed = !waiting && (snap.hasError || d == null || d.isEmpty);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 8, 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text('Download video as',
                            style: Theme.of(context)
                                .textTheme
                                .titleLarge
                                ?.copyWith(fontWeight: FontWeight.w700)),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                _header(
                  title: d?.title,
                  sub: d == null ? widget.source : '${d.byline.isEmpty ? '' : '${d.byline}  ·  '}${widget.source}',
                  thumb: d?.thumbnail ?? widget.previewThumb,
                  loading: waiting,
                ),
                if (waiting)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 8, 20, 28),
                    child: LinearProgressIndicator(),
                  )
                else if (failed)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(snap.hasError
                            ? friendlyError(snap.error)
                            : 'No downloadable file was found for this video.'),
                        const SizedBox(height: 12),
                        FilledButton.tonalIcon(
                          onPressed: _retry,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Try again'),
                        ),
                      ],
                    ),
                  )
                else ...[
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      children: [
                        if (_audios.isNotEmpty) _section('Music'),
                        for (final c in _audios) _row(c),
                        if (_videos.isNotEmpty) _section('Video'),
                        for (final c in _videos) _row(c),
                      ],
                    ),
                  ),
                  if (_note.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                      child: Text(_note,
                          style: Theme.of(context).textTheme.labelSmall),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                    child: SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: cs.primary,
                          foregroundColor: cs.onPrimary,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(26)),
                        ),
                        onPressed: _selected == null ? null : () => _download(d!),
                        child: const Text('Download',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w700)),
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// A failure whose message is already written for the person.
class SheetError implements Exception {
  final String message;
  const SheetError(this.message);
  @override
  String toString() => message;
}

/// A short, readable reason for a failure.
String friendlyError(Object? e) {
  if (e is SheetError) return e.message;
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
  if (t.contains('purchase') || t.contains('rental')) {
    return 'This video must be bought or rented on YouTube, so it cannot be '
        'downloaded.';
  }
  if (RegExp(r'\bage\b|agerestrict|age.restrict').hasMatch(t) ||
      t.contains('sign in') ||
      t.contains('login')) {
    return 'This video needs a sign-in to play (age limit, members only or '
        'private), so it cannot be downloaded.';
  }
  if (t.contains('live') || t.contains('stream')) {
    return 'This is a live stream or has no downloadable file right now. '
        'Try again after it ends.';
  }
  return 'Could not read this video. Check the link and try again.';
}
