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
    return 'other';
  }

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
    final vid = _sum(_rows.where((r) => _kind(r.item.fileName) == 'video'));
    final aud = _sum(_rows.where((r) => _kind(r.item.fileName) == 'audio'));
    final oth = total - vid - aud;
    final picked = [for (final r in _rows) if (_sel.contains(r.item.id)) r];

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
              Padding(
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
                    SizedBox(
                      width: 104,
                      height: 104,
                      child: CustomPaint(
                        painter: _RingPainter([
                          (vid, const Color(0xFFEF4444)),
                          (aud, const Color(0xFF8B5CF6)),
                          (oth, const Color(0xFF64748B)),
                        ], cs.outline.withOpacity(0.18)),
                        child: Center(
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('${_rows.length}',
                                    style: const TextStyle(
                                        fontSize: 22,
                                        fontWeight: FontWeight.w800)),
                                Text(tr('files'),
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        color: cs.onSurfaceVariant)),
                              ]),
                        ),
                      ),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(formatBytes(total),
                                style: const TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.5)),
                            Text(tr('used by SDM downloads'),
                                style: TextStyle(
                                    fontSize: 12.5,
                                    color: cs.onSurfaceVariant)),
                            const SizedBox(height: 10),
                            for (final l in [
                              ('Video', vid, const Color(0xFFEF4444)),
                              ('Audio', aud, const Color(0xFF8B5CF6)),
                              ('Other', oth, const Color(0xFF64748B)),
                            ])
                              if (l.$2 > 0)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 3),
                                  child: Row(children: [
                                    Container(
                                        width: 9,
                                        height: 9,
                                        decoration: BoxDecoration(
                                            color: l.$3,
                                            shape: BoxShape.circle)),
                                    const SizedBox(width: 8),
                                    Text(tr(l.$1),
                                        style: const TextStyle(fontSize: 13)),
                                    const Spacer(),
                                    Text(
                                        '${total == 0 ? 0 : (l.$2 * 100 / total).round()}%',
                                        style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: cs.onSurfaceVariant)),
                                  ]),
                                ),
                          ]),
                    ),
                  ]),
                ),
              ),
              SizedBox(
                height: 48,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    for (final f in [
                      ('all', 'All', total),
                      ('video', 'Video', vid),
                      ('audio', 'Audio', aud),
                      ('other', 'Other', oth),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 8, top: 6, bottom: 6),
                        child: ChoiceChip(
                          label: Text('${tr(f.$2)} · ${formatBytes(f.$3)}'),
                          selected: _filter == f.$1,
                          onSelected: (_) => setState(() => _filter = f.$1),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: shown.isEmpty
                    ? Center(
                        child: T('Nothing here',
                            style: TextStyle(color: cs.onSurfaceVariant)))
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                        itemCount: shown.length,
                        itemBuilder: (_, i) {
                          final r = shown[i];
                          final on = _sel.contains(r.item.id);
                          final share = _rows.isEmpty
                              ? 0.0
                              : (r.size / _rows.first.size).clamp(0.0, 1.0);
                          void toggle() => setState(
                              () => on ? _sel.remove(r.item.id) : _sel.add(r.item.id));
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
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
                                        path: r.item.savePath,
                                        size: 60,
                                        coverFile: r.item.thumb),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(cleanFileName(r.item.fileName),
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                  height: 1.25)),
                                          const SizedBox(height: 4),
                                          Text(
                                              '${formatBytes(r.size)} · ${_age(r.when)}',
                                              style: TextStyle(
                                                  fontSize: 12.5,
                                                  color: cs.onSurfaceVariant)),
                                          const SizedBox(height: 6),
                                          ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(3),
                                            child: LinearProgressIndicator(
                                                value: share,
                                                minHeight: 3,
                                                backgroundColor: cs.outline
                                                    .withOpacity(0.15)),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Icon(
                                        on
                                            ? Icons.check_circle_rounded
                                            : Icons.radio_button_unchecked,
                                        color: on
                                            ? cs.primary
                                            : cs.onSurfaceVariant),
                                  ]),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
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

/// Round chart of the storage split (video / audio / other).
class _RingPainter extends CustomPainter {
  final List<(int, Color)> parts;
  final Color track;
  _RingPainter(this.parts, this.track);

  @override
  void paint(Canvas canvas, Size size) {
    const w = 12.0;
    final rect = Offset.zero & size;
    final r = rect.deflate(w / 2);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(r, 0, 6.2832, false, p..color = track);
    final total = parts.fold<int>(0, (a, b) => a + b.$1);
    if (total <= 0) return;
    var start = -1.5708;
    const gap = 0.10;
    final live = parts.where((e) => e.$1 > 0).toList();
    for (final e in live) {
      var sweep = 6.2832 * e.$1 / total;
      final g = live.length > 1 ? gap : 0.0;
      if (sweep - g > 0.02) {
        canvas.drawArc(r, start + g / 2, sweep - g, false, p..color = e.$2);
      }
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_RingPainter o) => o.parts != parts || o.track != track;
}
