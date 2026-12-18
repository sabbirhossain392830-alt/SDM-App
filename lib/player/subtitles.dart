import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/services.dart';

import 'mkv_subs.dart';

/// One line of subtitles.
class SubCue {
  final int startMs;
  final int endMs;
  final String text;
  const SubCue(this.startMs, this.endMs, this.text);
}

/// A subtitle track stored inside the video file itself.
class EmbSub {
  final String label;
  final List<SubCue> cues;
  const EmbSub(this.label, this.cues);
}

String _cleanCue(String t) => t
    .replaceAll(RegExp(r'\{[^}]*\}'), '')
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll(r'\N', '\n')
    .replaceAll(r'\n', '\n')
    .trim();

List<EmbSub> _toEmb(List<dynamic> r) {
  final out = <EmbSub>[];
  for (final e in r) {
    final m = e as Map;
    final cues = <SubCue>[];
    for (final c in (m['cues'] as List)) {
      final l = c as List;
      final txt = _cleanCue(l[2].toString());
      if (txt.isEmpty) continue;
      cues.add(SubCue((l[0] as num).toInt(), (l[1] as num).toInt(), txt));
    }
    cues.sort((a, b) => a.startMs.compareTo(b.startMs));
    if (cues.isNotEmpty) out.add(EmbSub(m['label'].toString(), cues));
  }
  return out;
}

Isolate? _scanIso;
ReceivePort? _scanPort;

/// Stops a subtitle scan that is still running in the background.
void cancelEmbeddedScan() {
  try {
    _scanIso?.kill(priority: Isolate.immediate);
  } catch (_) {}
  _scanPort?.close();
  _scanIso = null;
  _scanPort = null;
}

/// Subtitle tracks stored inside the video. For Matroska files the tracks
/// come back at once (empty at first) and their lines are filled in while
/// the file is read; [onMore] is called each time more lines arrived.
/// [startFrac] (0..1) is where in the movie reading starts, so the lines for
/// the part being watched come first.
Future<List<EmbSub>> readEmbeddedSubs(String path,
    {double startFrac = 0, void Function()? onMore}) async {
  final ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
  if (ext == 'mkv' || ext == 'webm' || ext == 'mka') {
    try {
      cancelEmbeddedScan();
      final port = ReceivePort();
      _scanPort = port;
      final first = Completer<List<EmbSub>>();
      final byNum = <int, EmbSub>{};
      port.listen((m) {
        if (m is! Map) return;
        if (m['t'] != null) {
          if (first.isCompleted) return;
          final out = <EmbSub>[];
          for (final e in (m['t'] as List)) {
            final n = (e as Map)['n'] as int;
            final s = EmbSub(e['label'].toString(), <SubCue>[]);
            byNum[n] = s;
            out.add(s);
          }
          first.complete(out);
        } else if (m['c'] != null) {
          var changed = false;
          (m['c'] as Map).forEach((k, v) {
            final s = byNum[k as int];
            if (s == null) return;
            for (final l in (v as List)) {
              final txt = _cleanCue((l as List)[2].toString());
              if (txt.isEmpty) continue;
              s.cues.add(SubCue((l[0] as num).toInt(), (l[1] as num).toInt(), txt));
              changed = true;
            }
            s.cues.sort((a, b) => a.startMs.compareTo(b.startMs));
          });
          if (changed) onMore?.call();
        } else if (m['d'] != null) {
          port.close();
          if (!first.isCompleted) first.complete(const []);
        }
      });
      _scanIso = await Isolate.spawn(mkvScanEntry, [port.sendPort, path, startFrac]);
      final r = await first.future.timeout(const Duration(seconds: 12),
          onTimeout: () => const <EmbSub>[]);
      if (r.isNotEmpty) return r;
    } catch (_) {}
  }
  try {
    final r = await const MethodChannel('drom/archive')
        .invokeMethod<List<dynamic>>('subtracks', {'path': path});
    final out = <EmbSub>[];
    for (final e in r ?? const []) {
      final m = e as Map;
      final cues = <SubCue>[];
      for (final c in (m['cues'] as List)) {
        final l = c as List;
        final txt = _cleanCue(l[2].toString());
        if (txt.isEmpty) continue;
        cues.add(SubCue((l[0] as num).toInt(), (l[1] as num).toInt(), txt));
      }
      cues.sort((a, b) => a.startMs.compareTo(b.startMs));
      if (cues.isNotEmpty) out.add(EmbSub(m['label'].toString(), cues));
    }
    return out;
  } catch (_) {
    return const [];
  }
}

String _lowerExt(String p) {
  final d = p.lastIndexOf('.');
  return d < 0 ? '' : p.substring(d + 1).toLowerCase();
}

String _baseOf(String p) {
  final n = p.substring(p.lastIndexOf('/') + 1);
  final d = n.lastIndexOf('.');
  return (d < 0 ? n : n.substring(0, d)).toLowerCase();
}

/// Every .srt / .vtt the person could mean for this video: next to it, in a
/// Subs / Subtitles folder beside it, or in the Download folder. Files that
/// carry the video's name come first.
Future<List<String>> findSubtitleFiles(String videoPath) async {
  final cut = videoPath.lastIndexOf('/');
  if (cut < 0) return const [];
  final dir = videoPath.substring(0, cut);
  final vbase = _baseOf(videoPath);
  final dirs = <String>{
    dir,
    '$dir/Subs',
    '$dir/Subtitles',
    '$dir/subs',
    '/storage/emulated/0/Download',
    '/storage/emulated/0/Download/Subtitles',
  };
  final found = <String>[];
  for (final d in dirs) {
    try {
      final dd = Directory(d);
      if (!await dd.exists()) continue;
      await for (final e in dd.list(followLinks: false)) {
        if (e is! File) continue;
        final x = _lowerExt(e.path);
        if (x == 'srt' || x == 'vtt') found.add(e.path);
        if (found.length > 400) break;
      }
    } catch (_) {}
  }
  int rank(String f) {
    final b = _baseOf(f);
    if (b == vbase) return 0;
    if (b.startsWith(vbase) || vbase.startsWith(b)) return 1;
    return f.startsWith('$dir/') && !f.substring(dir.length + 1).contains('/')
        ? 2
        : 3;
  }

  found.sort((a, b) {
    final r = rank(a).compareTo(rank(b));
    return r != 0 ? r : a.toLowerCase().compareTo(b.toLowerCase());
  });
  // only the ones that carry the name, plus a handful of others to pick from
  return found.length > 30 ? found.sublist(0, 30) : found;
}

/// The file that surely belongs to the video (same name, maybe with a
/// language tag: movie.en.srt), or null.
String? bestSubtitleFor(String videoPath, List<String> files) {
  final vbase = _baseOf(videoPath);
  for (final f in files) {
    if (_baseOf(f) == vbase) return f;
  }
  for (final f in files) {
    if (_baseOf(f).startsWith('$vbase.')) return f;
  }
  return null;
}

/// Reads and parses one subtitle file (UTF-8, UTF-16 or old 8-bit text).
Future<List<SubCue>> readSubtitleFile(String path) async {
  try {
    final bytes = await File(path).readAsBytes();
    String text;
    if (bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      text = String.fromCharCodes([
        for (var i = 2; i + 1 < bytes.length; i += 2)
          bytes[i] | (bytes[i + 1] << 8)
      ]);
    } else if (bytes.length > 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      text = String.fromCharCodes([
        for (var i = 2; i + 1 < bytes.length; i += 2)
          (bytes[i] << 8) | bytes[i + 1]
      ]);
    } else {
      try {
        text = utf8.decode(bytes);
      } catch (_) {
        text = latin1.decode(bytes);
      }
    }
    return parseSubtitles(text);
  } catch (_) {
    return const [];
  }
}

final RegExp _time = RegExp(
    r'(?:(\d+):)?(\d{1,2}):(\d{1,2})[,.](\d{1,3})\s*-->\s*(?:(\d+):)?(\d{1,2}):(\d{1,2})[,.](\d{1,3})');

int _ms(String? h, String m, String s, String f) {
  final frac = int.parse(f.padRight(3, '0').substring(0, 3));
  return ((int.tryParse(h ?? '0') ?? 0) * 3600 +
              int.parse(m) * 60 +
              int.parse(s)) *
          1000 +
      frac;
}

List<SubCue> parseSubtitles(String raw) {
  final text = raw.replaceAll('\r', '').replaceFirst('﻿', '');
  final out = <SubCue>[];
  for (final block in text.split(RegExp(r'\n\s*\n'))) {
    final lines = block.split('\n');
    final ti = lines.indexWhere((l) => l.contains('-->'));
    if (ti < 0) continue;
    final m = _time.firstMatch(lines[ti]);
    if (m == null) continue;
    final body = lines
        .sublist(ti + 1)
        .join('\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll(RegExp(r'\{\\[^}]*\}'), '')
        .trim();
    if (body.isEmpty) continue;
    out.add(SubCue(_ms(m[1], m[2]!, m[3]!, m[4]!), _ms(m[5], m[6]!, m[7]!, m[8]!),
        body));
  }
  out.sort((a, b) => a.startMs.compareTo(b.startMs));
  return out;
}

/// The line to show at [ms] (binary search), or null.
String? cueAt(List<SubCue> cues, int ms) {
  var lo = 0, hi = cues.length - 1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final c = cues[mid];
    if (ms < c.startMs) {
      hi = mid - 1;
    } else if (ms > c.endMs) {
      lo = mid + 1;
    } else {
      return c.text;
    }
  }
  return null;
}
