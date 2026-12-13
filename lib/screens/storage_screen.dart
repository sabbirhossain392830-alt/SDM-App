import 'dart:io';

import 'package:flutter/material.dart';

import '../download_manager.dart';
import '../l10n.dart';
import '../media_thumb.dart';
import '../models.dart';
import '../player/player_screen.dart' show cleanFileName;
import '../theme.dart';

class _Row {
  final DownloadItem item;
  final int size;
  final DateTime when;
  _Row(this.item, this.size, this.when);
}

/// How much room the downloads take, biggest first, and a quick way to
/// delete old or large files in one go.
class StorageScreen extends StatefulWidget {
  const StorageScreen({super.key});

  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  final dm = DownloadManager.instance;
  List<_Row> _rows = const [];
  bool _loading = true;
  String _filter = 'all'; // all / video / audio / other
  final Set<String> _sel = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  static String _kind(String name) {
    final e = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    if (const ['mp4', 'mkv', 'webm', 'avi', 'mov', '3gp', 'ts', 'flv', 'm4v']
        .contains(e)) {
      return 'video';
    }
    if (const ['mp3', 'm4a', 'aac', 'wav', 'flac', 'ogg', 'opus'].contains(e)) {
      return 'audio';
    }
    if (const ['zip', 'rar', '7z', 'tar', 'gz', 'xz', 'bz2'].contains(e)) {
      return 'zip';
    }
    if (const ['apk', 'xapk', 'apks'].contains(e)) return 'app';
    return 'other';
  }

  static const _cats = <(String, String, IconData, Color)>[
    ('video', 'Video', Icons.movie_rounded, Color(0xFFEF4444)),
    ('audio', 'Audio', Icons.music_note_rounded, Color(0xFF8B5CF6)),
    ('zip', 'Zip', Icons.folder_zip_rounded, Color(0xFFF59E0B)),
    ('app', 'Apps', Icons.android_rounded, Color(0xFF22C55E)),
    ('other', 'Other', Icons.insert_drive_file_rounded, Color(0xFF64748B)),
  ];

  Future<void> _load() async {
    final rows = <_Row>[];
    for (final it in List<DownloadItem>.of(dm.items)) {
      if (it.status != DlStatus.completed) continue;
      try {
        final st = await File(it.savePath).stat();
        if (st.type == FileSystemEntityType.notFound) continue;
        rows.add(_Row(it, st.size, st.modified));
      } catch (_) {}
    }
    rows.sort((a, b) => b.size.compareTo(a.size));
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _loading = false;
      _sel.removeWhere((id) => !rows.any((r) => r.item.id == id));
    });
  }

  int _sum(Iterable<_Row> r) => r.fold(0, (a, b) => a + b.size);

  String _age(DateTime d) {
    final days = DateTime.now().difference(d).inDays;
    if (days < 1) return tr('Today');
    if (days < 30) return '$days ${tr('days ago')}';
    if (days < 365) return '${days ~/ 30} ${tr('months ago')}';
    return '${days ~/ 365} ${tr('years ago')}';
  }

  Future<void> _deleteSelected() async {
    final chosen = [for (final r in _rows) if (_sel.contains(r.item.id)) r];
    if (chosen.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${tr('Delete')} ${chosen.length} ${tr('files')}?'),
        content: Text(
            '${formatBytes(_sum(chosen))} ${tr('will be freed. The files are deleted from your phone.')}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const T('Cancel')),
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(ctx).colorScheme.error),
              onPressed: () => Navigator.pop(ctx, true),
              child: const T('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _loading = true);
    await dm.removeMany([for (final r in chosen) r.item], deleteFiles: true);
    _sel.clear();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = _filter == 'all'
        ? _rows
        : [for (final r in _rows) if (_kind(r.item.fileName) == _filter) r];
    final total = _sum(_rows);
    final per = <String, int>{
      for (final c in _cats)
        c.$1: _sum(_rows.where((r) => _kind(r.item.fileName) == c.$1))
    };
    final cnt = <String, int>{
      for (final c in _cats)
        c.$1: _rows.where((r) => _kind(r.item.fileName) == c.$1).length
    };
    final picked = [for (final r in _rows) if (_sel.contains(r.item.id)) r];
    final cats = [for (final c in _cats) if (cnt[c.$1]! > 0) c];

    Widget header() => Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  cs.primaryContainer.withOpacity(0.55),
                  cs.surfaceContainerHighest.withOpacity(0.35),
                ],
              ),
              border: Border.all(color: cs.outline.withOpacity(0.15)),
            ),
            child: Row(children: [
              // the ring fills up when the page opens
              TweenAnimationBuilder<double>(
                key: ValueKey('${_rows.length}_$total'),
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 900),
                curve: Curves.easeOutCubic,
                builder: (_, t, __) => SizedBox(
                  width: 124,
                  height: 124,
                  child: CustomPaint(
                    painter: _RingPainter([
                      for (final c in _cats) (per[c.$1]!, c.$4),
                    ], cs.outline.withOpacity(0.18), t,
                        _filter == 'all' ? null : _filter, _cats),
                    child: Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text('${_rows.length}',
                            style: const TextStyle(
                                fontSize: 24, fontWeight: FontWeight.w800)),
                        Text(tr('files'),
                            style: TextStyle(
                                fontSize: 11.5, color: cs.onSurfaceVariant)),
                      ]),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(children: [
                  for (final c in cats)
                    InkWell(
                      onTap: () => setState(
                          () => _filter = _filter == c.$1 ? 'all' : c.$1),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                            border: Border(
                                bottom: BorderSide(
                                    color: cs.outline.withOpacity(0.18)))),
                        child: Row(children: [
                          Container(
                              width: 9,
                              height: 9,
                              decoration: BoxDecoration(
                                  color: c.$4, shape: BoxShape.circle)),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Text(tr(c.$2),
                                  style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: _filter == c.$1
                                          ? FontWeight.w800
                                          : FontWeight.w500))),
                          Text(formatBytes(per[c.$1]!),
                              style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: c.$4)),
                          SizedBox(
                            width: 44,
                            child: Text(
                                '${total == 0 ? '0' : (per[c.$1]! * 100 / total).toStringAsFixed(1)}%',
                                textAlign: TextAlign.end,
                                style: TextStyle(
                                    fontSize: 12,
                                    color: cs.onSurfaceVariant)),
                          ),
                        ]),
                      ),
                    ),
                ]),
              ),
            ]),
          ),
        );

    Widget summary() => Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withOpacity(0.35),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              runSpacing: 4,
              children: [
                for (final e in [
                  ('Total', formatBytes(total)),
                  ('Files', '${_rows.length}'),
                  ('Types', '${cats.length}'),
                  (
                    'Biggest',
                    _rows.isEmpty ? '-' : formatBytes(_rows.first.size)
                  ),
                ])
                  Text.rich(TextSpan(children: [
                    TextSpan(
                        text: '${tr(e.$1)}: ',
                        style: TextStyle(
                            fontSize: 13, color: cs.onSurfaceVariant)),
                    TextSpan(
                        text: e.$2,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: cs.primary)),
                  ])),
              ],
            ),
          ),
        );

    Widget tiles() => Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: LayoutBuilder(builder: (_, bc) {
            final w = (bc.maxWidth - 10) / 2;
            return Wrap(spacing: 10, runSpacing: 10, children: [
              for (final c in cats)
                SizedBox(
                  width: w,
                  child: Material(
                    color: _filter == c.$1
                        ? c.$4.withOpacity(0.20)
                        : cs.surfaceContainerHighest.withOpacity(0.35),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                      side: BorderSide(
                          color: _filter == c.$1
                              ? c.$4
                              : cs.outline.withOpacity(0.12),
                          width: _filter == c.$1 ? 1.6 : 1),
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(18),
                      onTap: () => setState(
                          () => _filter = _filter == c.$1 ? 'all' : c.$1),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                      color: c.$4.withOpacity(0.18),
                                      borderRadius: BorderRadius.circular(11)),
                                  child: Icon(c.$3, color: c.$4, size: 20),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(tr(c.$2),
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 15)),
                                ),
                                Text(
                                    '${total == 0 ? 0 : (per[c.$1]! * 100 / total).round()}%',
                                    style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        color: c.$4)),
                              ]),
                              const SizedBox(height: 10),
                              Text(formatBytes(per[c.$1]!),
                                  style: const TextStyle(
                                      fontSize: 19,
                                      fontWeight: FontWeight.w800)),
                              Text('${cnt[c.$1]} ${tr('files')}',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: cs.onSurfaceVariant)),
                              const SizedBox(height: 8),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: total == 0 ? 0 : per[c.$1]! / total,
                                  minHeight: 5,
                                  color: c.$4,
                                  backgroundColor: c.$4.withOpacity(0.14),
                                ),
                              ),
                            ]),
                      ),
                    ),
                  ),
                ),
            ]);
          }),
        );

    Widget row(_Row r) {
      final on = _sel.contains(r.item.id);
      final cat = _cats.firstWhere((c) => c.$1 == _kind(r.item.fileName));
      final share = _rows.isEmpty
          ? 0.0
          : (r.size / _rows.first.size).clamp(0.0, 1.0);
      void toggle() =>
          setState(() => on ? _sel.remove(r.item.id) : _sel.add(r.item.id));
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
        child: Material(
          color: on
              ? cs.primaryContainer.withOpacity(0.35)
              : cs.surfaceContainerHighest.withOpacity(0.35),
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: toggle,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(children: [
                MediaThumb(
                    path: r.item.savePath, size: 60, coverFile: r.item.thumb),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(cleanFileName(r.item.fileName),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w600, height: 1.25)),
                      const SizedBox(height: 4),
                      Text('${formatBytes(r.size)} · ${_age(r.when)}',
                          style: TextStyle(
                              fontSize: 12.5, color: cs.onSurfaceVariant)),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                            value: share,
                            minHeight: 3,
                            color: cat.$4,
                            backgroundColor: cat.$4.withOpacity(0.14)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                    on
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked,
                    color: on ? cs.primary : cs.onSurfaceVariant),
              ]),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const T('Storage'),
        actions: [
          if (shown.isNotEmpty)
            TextButton(
              onPressed: () => setState(() {
                final all = shown.every((r) => _sel.contains(r.item.id));
                for (final r in shown) {
                  all ? _sel.remove(r.item.id) : _sel.add(r.item.id);
                }
              }),
              child: const T('Select all'),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              Expanded(
                child: CustomScrollView(slivers: [
                  SliverToBoxAdapter(child: header()),
                  SliverToBoxAdapter(child: summary()),
                  SliverToBoxAdapter(child: tiles()),
                  if (shown.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(40),
                        child: Center(
                            child: T('Nothing here',
                                style:
                                    TextStyle(color: cs.onSurfaceVariant))),
                      ),
                    )
                  else
                    SliverList.builder(
                      itemCount: shown.length,
                      itemBuilder: (_, i) => row(shown[i]),
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 12)),
                ]),
              ),
              if (picked.isNotEmpty)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                            backgroundColor: cs.error,
                            padding: const EdgeInsets.symmetric(vertical: 14)),
                        onPressed: _deleteSelected,
                        icon: const Icon(Icons.delete_outline_rounded),
                        label: Text(
                            '${tr('Delete')} ${picked.length} · ${formatBytes(_sum(picked))}'),
                      ),
                    ),
                  ),
                ),
            ]),
    );
  }
}

/// Round chart of the storage split. [t] (0..1) grows the ring; the chosen
/// type is drawn thicker.
class _RingPainter extends CustomPainter {
  final List<(int, Color)> parts;
  final Color track;
  final double t;
  final String? focus;
  final List<(String, String, IconData, Color)> cats;
  _RingPainter(this.parts, this.track, this.t, this.focus, this.cats);

  @override
  void paint(Canvas canvas, Size size) {
    const w = 13.0;
    final r = (Offset.zero & size).deflate(w);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(r, 0, 6.2832, false, p..color = track);
    final total = parts.fold<int>(0, (a, b) => a + b.$1);
    if (total <= 0) return;
    var start = -1.5708;
    final live = [
      for (var i = 0; i < parts.length; i++)
        if (parts[i].$1 > 0) i
    ];
    final g = live.length > 1 ? 0.12 : 0.0;
    for (final i in live) {
      final sweep = 6.2832 * parts[i].$1 / total * t;
      final on = focus == null || focus == cats[i].$1;
      p.strokeWidth = focus == cats[i].$1 ? w + 4 : w;
      if (sweep - g > 0.02) {
        canvas.drawArc(r, start + g / 2, sweep - g, false,
            p..color = parts[i].$2.withOpacity(on ? 1 : 0.28));
      }
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_RingPainter o) => true;
}
