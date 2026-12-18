import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// Reads the text subtitle tracks stored inside a Matroska (.mkv / .webm)
/// file. Android's own media reader skips them, so the file is read here:
/// only the small element headers are looked at, the picture and sound data
/// are jumped over.
///
/// Returns `[{label, cues: [[startMs, endMs, text], ...]}, ...]`. Meant to be
/// run in an isolate (`compute`).
List<Map<String, dynamic>> parseMkvSubs(String path) {
  RandomAccessFile? f;
  try {
    f = File(path).openSync();
    return _Mkv(f).run();
  } catch (_) {
    return const [];
  } finally {
    try {
      f?.closeSync();
    } catch (_) {}
  }
}

class _Track {
  final int number;
  String codec = '';
  String lang = '';
  String name = '';
  bool subtitle = false;
  final List<List<Object>> cues = [];
  _Track(this.number);
}

class _Head {
  final int id;
  final int size; // -1 = unknown
  final int len; // header length
  const _Head(this.id, this.size, this.len);
}

class _Mkv {
  final RandomAccessFile f;
  late final int len = f.lengthSync();
  final Uint8List buf = Uint8List(32);
  int bufN = 0;
  int scale = 1000000;
  final Map<int, _Track> tracks = {};

  _Mkv(this.f);

  static int _vlen(int b) {
    for (var i = 0; i < 8; i++) {
      if (b & (0x80 >> i) != 0) return i + 1;
    }
    return 0;
  }

  /// Reads the element header at [pos]; the first bytes of the element are
  /// left in [buf].
  _Head? head(int pos) {
    if (pos < 0 || pos + 2 > len) return null;
    f.setPositionSync(pos);
    bufN = f.readIntoSync(buf, 0, 32);
    if (bufN < 2) return null;
    final il = _vlen(buf[0]);
    if (il == 0 || il > 4 || il + 1 > bufN) return null;
    var id = 0;
    for (var i = 0; i < il; i++) {
      id = (id << 8) | buf[i];
    }
    final sl = _vlen(buf[il]);
    if (sl == 0 || il + sl > bufN) return null;
    var size = buf[il] & (0xFF >> sl);
    var allOnes = size == (0xFF >> sl);
    for (var i = 1; i < sl; i++) {
      final b = buf[il + i];
      if (b != 0xFF) allOnes = false;
      size = (size << 8) | b;
    }
    return _Head(id, allOnes ? -1 : size, il + sl);
  }

  Uint8List bytesAt(int pos, int n) {
    f.setPositionSync(pos);
    final out = Uint8List(n);
    var got = 0;
    while (got < n) {
      final r = f.readIntoSync(out, got, n);
      if (r <= 0) break;
      got += r;
    }
    return got == n ? out : Uint8List.sublistView(out, 0, got);
  }

  static int _uint(Uint8List b, int off, int n) {
    var v = 0;
    for (var i = 0; i < n && off + i < b.length; i++) {
      v = (v << 8) | b[off + i];
    }
    return v;
  }

  int segEnd = 0;
  int firstCluster = -1;
  int segStart = 0;

  static String labelOf(_Track t) {
    final name = t.name.trim();
    final lang = t.lang.trim();
    return name.isNotEmpty
        ? (lang.isNotEmpty && !name.contains('[') && !name.contains(lang)
            ? '$name [$lang]'
            : name)
        : (lang.isNotEmpty ? lang : 'Subtitle ${t.number}');
  }

  /// Reads only the start of the file (up to the first Cluster): which text
  /// subtitle tracks exist. Gives them as [{n, label}].
  List<Map<String, Object>> open() {
    final h0 = head(0);
    if (h0 == null || h0.id != 0x1A45DFA3 || h0.size < 0) return const [];
    var pos = h0.len + h0.size;
    final seg = head(pos);
    if (seg == null || seg.id != 0x18538067) return const [];
    segStart = pos + seg.len;
    segEnd = seg.size < 0 ? len : (segStart + seg.size).clamp(0, len);
    pos = segStart;
    while (pos < segEnd) {
      final h = head(pos);
      if (h == null) break;
      final data = pos + h.len;
      if (h.id == 0x1F43B675) {
        firstCluster = pos;
        break;
      }
      if (h.size < 0) break;
      if (h.id == 0x1549A966) {
        final b = bytesAt(data, h.size.clamp(0, 4096));
        _kids(b, (id, off, size) {
          if (id == 0x2AD7B1) scale = _uint(b, off, size);
        });
      } else if (h.id == 0x1654AE6B) {
        readTracks(data, data + h.size);
      }
      pos = data + h.size;
    }
    if (firstCluster < 0) return const [];
    final list = tracks.values.where((t) => t.subtitle).toList()
      ..sort((a, b) => a.number.compareTo(b.number));
    return [
      for (final t in list.take(8)) {'n': t.number, 'label': labelOf(t)}
    ];
  }

  /// Finds a Cluster that starts at or after [guess] (jumping into the middle
  /// of the file). Null if none is found nearby.
  int? resync(int guess) {
    final n = 1 << 20;
    if (guess + 16 > segEnd) return null;
    final b = bytesAt(guess, n);
    for (var i = 0; i + 4 < b.length; i++) {
      if (b[i] == 0x1F && b[i + 1] == 0x43 && b[i + 2] == 0xB6 && b[i + 3] == 0x75) {
        final h = head(guess + i);
        if (h == null || h.id != 0x1F43B675 || h.size <= 0 || h.size > (64 << 20)) {
          continue;
        }
        final nx = head(guess + i + h.len + h.size);
        if (nx != null && (nx.id == 0x1F43B675 || nx.id == 0x1C53BB6B)) {
          return guess + i;
        }
      }
    }
    return null;
  }

  /// Walks the clusters; [emit] is called now and then with the new cues
  /// ({track number: [[start, end, text], ...]}) so subtitles can show up
  /// while the rest of the file is still being read.
  void scan(double startFrac, void Function(Map<int, List<List<Object>>>) emit) {
    final sent = <int, int>{};
    final sw = Stopwatch()..start();
    var last = 0;
    void flush() {
      final out = <int, List<List<Object>>>{};
      tracks.forEach((n, t) {
        if (!t.subtitle) return;
        final from = sent[n] ?? 0;
        if (t.cues.length > from) {
          out[n] = t.cues.sublist(from).map((e) => e.toList()).toList();
          sent[n] = t.cues.length;
        }
      });
      if (out.isNotEmpty) emit(out);
    }

    void walk(int from, int to) {
      var pos = from;
      while (pos < to) {
        final h = head(pos);
        if (h == null) break;
        final data = pos + h.len;
        if (h.id == 0x1F43B675) {
          pos = cluster(data, h.size < 0 ? segEnd : (data + h.size).clamp(0, segEnd),
              h.size < 0);
          if (sw.elapsedMilliseconds - last > 600) {
            last = sw.elapsedMilliseconds;
            flush();
          }
          continue;
        }
        if (h.size < 0) break;
        pos = data + h.size;
      }
    }

    var startPos = firstCluster;
    if (startFrac > 0.03) {
      final g = segStart + ((segEnd - segStart) * startFrac).round();
      startPos = resync(g) ?? firstCluster;
    }
    walk(startPos, segEnd);
    if (startPos > firstCluster) walk(firstCluster, startPos);
    flush();
  }

  List<Map<String, dynamic>> run() {
    final h0 = head(0);
    if (h0 == null || h0.id != 0x1A45DFA3 || h0.size < 0) return const [];
    var pos = h0.len + h0.size;
    // the Segment
    final seg = head(pos);
    if (seg == null || seg.id != 0x18538067) return const [];
    final start = pos + seg.len;
    final end = seg.size < 0 ? len : (start + seg.size).clamp(0, len);
    pos = start;
    while (pos < end) {
      final h = head(pos);
      if (h == null) break;
      final data = pos + h.len;
      if (h.id == 0x1F43B675) {
        pos = cluster(data, h.size < 0 ? end : (data + h.size).clamp(0, end),
            h.size < 0);
        continue;
      }
      if (h.size < 0) break;
      if (h.id == 0x1549A966) {
        final b = bytesAt(data, h.size.clamp(0, 4096));
        _kids(b, (id, off, size) {
          if (id == 0x2AD7B1) scale = _uint(b, off, size);
        });
      } else if (h.id == 0x1654AE6B) {
        readTracks(data, data + h.size);
        // no text subtitle track in the file: no need to walk the whole movie
        if (!tracks.values.any((t) => t.subtitle)) return const [];
      }
      pos = data + h.size;
    }
    final out = <Map<String, dynamic>>[];
    final list = tracks.values
        .where((t) => t.subtitle && t.cues.isNotEmpty)
        .toList()
      ..sort((a, b) => a.number.compareTo(b.number));
    for (final t in list.take(8)) {
      final cues = [...t.cues]
        ..sort((a, b) => (a[0] as int).compareTo(b[0] as int));
      final name = t.name.trim();
      final lang = t.lang.trim();
      final label = name.isNotEmpty
          ? (lang.isNotEmpty && !name.contains('[') && !name.contains(lang)
              ? '$name [$lang]'
              : name)
          : (lang.isNotEmpty ? lang : 'Subtitle ${t.number}');
      out.add({'label': label, 'cues': cues});
    }
    return out;
  }

  /// Walks the children of an element held in memory.
  static void _kids(
      Uint8List b, void Function(int id, int off, int size) on) {
    var p = 0;
    while (p + 2 <= b.length) {
      final il = _vlen(b[p]);
      if (il == 0 || il > 4 || p + il >= b.length) return;
      var id = 0;
      for (var i = 0; i < il; i++) {
        id = (id << 8) | b[p + i];
      }
      final sl = _vlen(b[p + il]);
      if (sl == 0 || p + il + sl > b.length) return;
      var size = b[p + il] & (0xFF >> sl);
      for (var i = 1; i < sl; i++) {
        size = (size << 8) | b[p + il + i];
      }
      final off = p + il + sl;
      if (size < 0 || off + size > b.length) {
        // cut short: still report what fits
        on(id, off, (b.length - off).clamp(0, b.length));
        return;
      }
      on(id, off, size);
      p = off + size;
    }
  }

  void readTracks(int start, int end) {
    var pos = start;
    while (pos < end) {
      final h = head(pos);
      if (h == null || h.size < 0) break;
      final data = pos + h.len;
      if (h.id == 0xAE && h.size <= (1 << 20)) {
        final b = bytesAt(data, h.size);
        int number = -1, type = 0;
        String codec = '', lang = '', bcp = '', name = '';
        _kids(b, (id, off, size) {
          switch (id) {
            case 0xD7:
              number = _uint(b, off, size);
            case 0x83:
              type = _uint(b, off, size);
            case 0x86:
              codec = utf8.decode(Uint8List.sublistView(b, off, off + size),
                  allowMalformed: true);
            case 0x22B59C:
              lang = utf8.decode(Uint8List.sublistView(b, off, off + size),
                  allowMalformed: true);
            case 0x22B59D:
              bcp = utf8.decode(Uint8List.sublistView(b, off, off + size),
                  allowMalformed: true);
            case 0x536E:
              name = utf8.decode(Uint8List.sublistView(b, off, off + size),
                  allowMalformed: true);
          }
        });
        if (number >= 0) {
          final t = _Track(number)
            ..codec = codec.replaceAll('\u0000', '')
            ..lang = (bcp.isNotEmpty ? bcp : lang).replaceAll('\u0000', '')
            ..name = name.replaceAll('\u0000', '')
            ..subtitle = type == 17 &&
                (codec.startsWith('S_TEXT') || codec.startsWith('D_WEBVTT'));
          tracks[number] = t;
        }
      }
      pos = data + h.size;
    }
  }

  /// Walks one Cluster; returns where the next element starts.
  int cluster(int start, int end, bool unknownSize) {
    var ct = 0;
    var pos = start;
    while (pos < end) {
      final h = head(pos);
      if (h == null) return end;
      // an unknown-size cluster ends where the next top-level element begins
      if (unknownSize &&
          (h.id == 0x1F43B675 ||
              h.id == 0x1C53BB6B ||
              h.id == 0x1254C367 ||
              h.id == 0x1043A770 ||
              h.id == 0x1941A469)) {
        return pos;
      }
      if (h.size < 0) return end;
      final data = pos + h.len;
      if (h.id == 0xE7) {
        final b = bytesAt(data, h.size.clamp(0, 8));
        ct = _uint(b, 0, b.length);
      } else if (h.id == 0xA3) {
        final c = readBlock(data, h.len, h.size, ct);
        if (c != null) addCue(c, 3000);
      } else if (h.id == 0xA0) {
        group(data, data + h.size, ct);
      }
      pos = data + h.size;
    }
    return end;
  }

  void group(int start, int end, int ct) {
    List<Object>? cue;
    int? track;
    var dur = 3000;
    var pos = start;
    while (pos < end) {
      final h = head(pos);
      if (h == null || h.size < 0) break;
      final data = pos + h.len;
      if (h.id == 0xA1) {
        final c = readBlock(data, h.len, h.size, ct);
        if (c != null) {
          cue = c;
          track = c[0] as int;
        }
      } else if (h.id == 0x9B) {
        final b = bytesAt(data, h.size.clamp(0, 8));
        dur = (_uint(b, 0, b.length) * scale / 1000000).round();
      }
      pos = data + h.size;
    }
    if (cue != null && track != null) addCue(cue, dur);
  }

  void addCue(List<Object> c, int durMs) {
    final t = tracks[c[0] as int];
    if (t == null || t.cues.length > 30000) return;
    final start = c[1] as int;
    t.cues.add([start, start + (durMs <= 0 ? 3000 : durMs), c[2] as String]);
  }

  /// A block: returns [track, startMs, text] for text subtitle tracks only.
  /// [hl] is the element header length, whose first bytes are still in [buf].
  List<Object>? readBlock(int data, int hl, int size, int ct) {
    Uint8List b;
    int o;
    if (hl + 8 <= bufN) {
      b = buf;
      o = hl;
    } else {
      b = bytesAt(data, 8);
      o = 0;
    }
    if (b.length < o + 4) return null;
    final tl = _vlen(b[o]);
    if (tl == 0 || tl > 4) return null;
    var track = b[o] & (0xFF >> tl);
    for (var i = 1; i < tl; i++) {
      track = (track << 8) | b[o + i];
    }
    final t = tracks[track];
    if (t == null || !t.subtitle) return null;
    var rel = (b[o + tl] << 8) | b[o + tl + 1];
    if (rel > 0x7FFF) rel -= 0x10000;
    final bodyLen = size - tl - 3;
    if (bodyLen <= 0 || bodyLen > 65536) return null;
    final body = bytesAt(data + tl + 3, bodyLen);
    var text = utf8.decode(body, allowMalformed: true);
    if (t.codec.contains('ASS') || t.codec.contains('SSA')) {
      // ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
      var c = 0, p = 0;
      while (c < 8 && p >= 0) {
        p = text.indexOf(',', p);
        if (p >= 0) {
          p++;
          c++;
        }
      }
      if (p >= 0 && c == 8) text = text.substring(p);
    }
    final startMs = ((ct + rel) * scale / 1000000).round();
    return [track, startMs < 0 ? 0 : startMs, text];
  }
}

/// Entry point of the scanning isolate: [port, path, startFrac].
/// Messages: {'t': [{n,label}]} once, {'c': {track: cues}} many times,
/// {'d': 1} at the end.
void mkvScanEntry(List<Object> a) {
  final port = a[0] as SendPort;
  final path = a[1] as String;
  final frac = (a[2] as num).toDouble();
  RandomAccessFile? f;
  var sentTracks = false;
  try {
    f = File(path).openSync();
    final m = _Mkv(f);
    final t = m.open();
    port.send({'t': t});
    sentTracks = true;
    if (t.isNotEmpty) m.scan(frac, (c) => port.send({'c': c}));
  } catch (_) {
    if (!sentTracks) port.send({'t': const []});
  } finally {
    try {
      f?.closeSync();
    } catch (_) {}
    port.send({'d': 1});
  }
}
