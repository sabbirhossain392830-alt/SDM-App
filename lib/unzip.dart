import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n.dart';
import 'download_manager.dart';
import 'link_intake.dart' show rootNavigatorKey;
import 'player/player_screen.dart' show isPlayable, playInSdm;
import 'open_file.dart' show openExternal;

/// What to do with a downloaded zip: unzip it here, or open it elsewhere.
Future<void> zipActions(String path) async {
  final ctx = rootNavigatorKey.currentContext;
  if (ctx == null) return openExternal(path);
  final name = path.split('/').last;
  final pick = await showModalBottomSheet<String>(
    context: ctx,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text(name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        ),
        ListTile(
          leading: const Icon(Icons.folder_zip_rounded),
          title: const T('Extract here'),
          subtitle: const T('Unzip into a new folder next to the file'),
          onTap: () => Navigator.pop(c, 'x'),
        ),
        ListTile(
          leading: const Icon(Icons.open_in_new_rounded),
          title: const T('Open with another app'),
          onTap: () => Navigator.pop(c, 'o'),
        ),
        const SizedBox(height: 8),
      ]),
    ),
  );
  if (pick == 'x') {
    await extractZip(path);
  } else if (pick == 'o') {
    await openExternal(path);
  }
}

String _outFolder(String zipPath) {
  final cut = zipPath.lastIndexOf('/');
  final dir = zipPath.substring(0, cut);
  var base = zipPath.substring(cut + 1);
  final dot = base.lastIndexOf('.');
  if (dot > 0) base = base.substring(0, dot);
  var out = '$dir/$base';
  var n = 1;
  while (Directory(out).existsSync()) {
    out = '$dir/$base ($n)';
    n++;
  }
  return out;
}

/// Runs in a background isolate. Returns the number of files written.
int _unzipJob(List<String> a) {
  final zip = a[0], out = a[1];
  final pw = a[2].isEmpty ? null : a[2];
  try {
    extractFileToDisk(zip, out, password: pw);
  } catch (e) {
    try {
      Directory(out).deleteSync(recursive: true);
    } catch (_) {}
    rethrow;
  }
  var n = 0;
  for (final e in Directory(out).listSync(recursive: true)) {
    if (e is File) n++;
  }
  return n;
}

Future<void> extractZip(String path, {String password = ''}) async {
  final ctx = rootNavigatorKey.currentContext;
  if (ctx == null) return;
  final out = _outFolder(path);
  showDialog<void>(
    context: ctx,
    barrierDismissible: false,
    barrierColor: Colors.black54,
    builder: (_) => PopScope(
      canPop: false,
      child: _ExtractingDialog(name: path.split('/').last),
    ),
  );
  int? count;
  Object? err;
  try {
    final low = path.toLowerCase();
    if (low.endsWith('.7z') || low.endsWith('.rar')) {
      count = await const MethodChannel('drom/archive').invokeMethod<int>(
          'extract', {'path': path, 'out': out, 'password': password});
    } else {
      count = await compute(_unzipJob, [path, out, password]);
    }
  } catch (e) {
    err = e;
  }
  final c2 = rootNavigatorKey.currentContext;
  if (c2 == null) return;
  Navigator.of(c2, rootNavigator: true).pop(); // progress dialog
  if (!c2.mounted) return;
  if (err == null) {
    final media = <String>[];
    try {
      for (final e in Directory(out).listSync(recursive: true)) {
        if (e is File && isPlayable(e.path)) media.add(e.path);
      }
      media.sort();
    } catch (_) {}
    await DownloadManager.instance.addExtracted(path, media);
    if (!c2.mounted) return;
    await showModalBottomSheet<void>(
      context: c2,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (c) => _ExtractedSheet(
          count: count ?? 0, out: out, media: media),
    );
    return;
  }
  // wrong / missing password, or a damaged zip: offer a password retry
  final field = TextEditingController();
  final retry = await showDialog<bool>(
    context: c2,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.lock_outline_rounded),
      title: const T('Could not extract'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const T('The file may be damaged or protected by a password.'),
        const SizedBox(height: 14),
        TextField(
          controller: field,
          obscureText: true,
          decoration: InputDecoration(hintText: tr('Password')),
        ),
      ]),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const T('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const T('Try again')),
      ],
    ),
  );
  if (retry == true && field.text.isNotEmpty) {
    await extractZip(path, password: field.text);
  }
}

/// Animated "Extracting…" card: the zip pulses and little files fly out of it.
class _ExtractingDialog extends StatefulWidget {
  final String name;
  const _ExtractingDialog({required this.name});

  @override
  State<_ExtractingDialog> createState() => _ExtractingDialogState();
}

class _ExtractingDialogState extends State<_ExtractingDialog>
    with SingleTickerProviderStateMixin {
  late final AnimationController _a =
      AnimationController(vsync: this, duration: const Duration(seconds: 2))
        ..repeat();

  @override
  void dispose() {
    _a.dispose();
    return super.dispose();
  }

  static const _fly = [
    (Icons.movie_rounded, Color(0xFFFF5252), -58.0, 0.0),
    (Icons.music_note_rounded, Color(0xFF7C4DFF), 0.0, 0.33),
    (Icons.image_rounded, Color(0xFF26A69A), 58.0, 0.66),
  ];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Material(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(28),
        child: Container(
          width: 290,
          padding: const EdgeInsets.fromLTRB(24, 26, 24, 24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(
              height: 120,
              width: 200,
              child: AnimatedBuilder(
                animation: _a,
                builder: (_, __) {
                  final t = _a.value;
                  final pulse = 1 + 0.06 * math.sin(t * 2 * math.pi);
                  return Stack(alignment: Alignment.bottomCenter, children: [
                    for (final f in _fly)
                      () {
                        final p = ((t - f.$4) % 1.0);
                        final up = Curves.easeOut.transform(p);
                        final op = p < 0.15
                            ? p / 0.15
                            : (p > 0.7 ? (1 - p) / 0.3 : 1.0);
                        return Positioned(
                          bottom: 36 + up * 62,
                          left: 100 - 15 + f.$3 * up,
                          child: Opacity(
                            opacity: op.clamp(0.0, 1.0),
                            child: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                  color: f.$2.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(9)),
                              child: Icon(f.$1, color: f.$2, size: 19),
                            ),
                          ),
                        );
                      }(),
                    Transform.scale(
                      scale: pulse,
                      child: Container(
                        width: 74,
                        height: 74,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                              colors: [Color(0xFF6FA3FF), Color(0xFF4A5BE0)],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight),
                          borderRadius: BorderRadius.circular(22),
                          boxShadow: [
                            BoxShadow(
                                color: const Color(0xFF4A5BE0)
                                    .withValues(alpha: 0.35),
                                blurRadius: 18 + 8 * math.sin(t * 2 * math.pi))
                          ],
                        ),
                        child: const Icon(Icons.folder_zip_rounded,
                            color: Colors.white, size: 40),
                      ),
                    ),
                  ]);
                },
              ),
            ),
            const SizedBox(height: 14),
            AnimatedBuilder(
              animation: _a,
              builder: (_, __) {
                final dots = '.' * (1 + (_a.value * 3).floor() % 3);
                return Text('${tr('Extracting').replaceAll('…', '')}$dots',
                    style: const TextStyle(
                        fontSize: 19, fontWeight: FontWeight.w700));
              },
            ),
            const SizedBox(height: 6),
            Text(widget.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
            const SizedBox(height: 18),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: const LinearProgressIndicator(minHeight: 6),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Shown when unzipping is done: the videos / songs inside, tap to play.
class _ExtractedSheet extends StatelessWidget {
  final int count;
  final String out;
  final List<String> media;
  const _ExtractedSheet(
      {required this.count, required this.out, required this.media});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.75),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 550),
            curve: Curves.elasticOut,
            builder: (_, v, child) => Transform.scale(scale: v, child: child),
            child: const Icon(Icons.check_circle_rounded,
                color: Color(0xFF2EB67D), size: 56),
          ),
          const SizedBox(height: 10),
          const T('Extracted',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text('$count ${tr('files')}',
              style: TextStyle(color: cs.onSurfaceVariant)),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 6, 24, 8),
            child: Text(out,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ),
          if (media.isNotEmpty) ...[
            const Divider(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Align(
                alignment: Alignment.centerLeft,
                child: T('Tap a video to play',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant)),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                children: [
                  for (final p in media)
                    ListTile(
                      dense: true,
                      leading: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12)),
                        child: Icon(Icons.play_arrow_rounded, color: cs.primary),
                      ),
                      title: Text(p.split('/').last,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      onTap: () {
                        Navigator.pop(context);
                        playInSdm(p);
                      },
                    ),
                ],
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const T('Done')),
            ),
          ),
        ]),
      ),
    );
  }
}
