import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

const _chan = MethodChannel('drom/player');

/// What is playing in the background right now.
class BgInfo {
  final String path;
  final String title;
  final bool playing;
  const BgInfo(this.path, this.title, this.playing);
}

/// Where the background player stopped (handed back to the video player).
class BgResume {
  final List<String> list;
  final int index;
  final Duration pos;
  final bool playing;
  final int repeat;
  const BgResume(this.list, this.index, this.pos, this.playing, this.repeat);
  String get path => list[index];
}

/// Keeps a song / the sound of a video playing after the player screen is
/// closed or the app is left. Lives for the whole app, so Back works nicely.
class BgAudio {
  BgAudio._() {
    _chan.setMethodCallHandler(_handle);
  }
  static final BgAudio instance = BgAudio._();

  final ValueNotifier<BgInfo?> info = ValueNotifier(null);

  /// Set by the open player screen: notification buttons / picture-in-picture
  /// while the screen itself is playing.
  void Function(String action)? fg;
  void Function(bool inPip)? onPip;

  AudioPlayer? _ap;
  StreamSubscription<PlayerState>? _sub;
  List<String> _list = [];
  int _i = 0;
  int _repeat = 0;
  bool _lastPlaying = false;

  bool get active => info.value != null;

  static String _title(String path) {
    var t = path.substring(path.lastIndexOf('/') + 1);
    final d = t.lastIndexOf('.');
    if (d > 0) t = t.substring(0, d);
    return t;
  }

  Future<dynamic> _handle(MethodCall call) async {
    if (call.method == 'noisy') {
      if (active) {
        if (_ap?.playing ?? false) await toggle();
      } else {
        fg?.call('noisy');
      }
    } else if (call.method == 'pip') {
      onPip?.call(call.arguments == true);
    } else if (call.method == 'bgAction') {
      final a = call.arguments as String?;
      if (active) {
        if (a == 'toggle') {
          await toggle();
        } else if (a == 'stop') {
          await stop();
        } else if (a == 'next') {
          await _skip(1);
        } else if (a == 'prev') {
          await _skip(-1);
        } else if (a != null && a.startsWith('seek:')) {
          await _ap?.seek(Duration(milliseconds: int.tryParse(a.substring(5)) ?? 0));
          _publish();
        }
      } else if (a != null) {
        fg?.call(a);
      }
    }
  }

  Future<bool> start({
    required List<String> list,
    required int index,
    required Duration pos,
    double speed = 1,
    int repeat = 0,
    bool playing = true,
  }) async {
    _list = list;
    _i = index;
    _repeat = repeat;
    try {
      final ap = _ap ??= AudioPlayer();
      await ap.setFilePath(list[index]);
      await ap.setSpeed(speed);
      await ap.seek(pos);
      _sub?.cancel();
      _lastPlaying = playing;
      _sub = ap.playerStateStream.listen(_onState);
      if (playing) unawaited(ap.play());
      _publish();
      return true;
    } catch (_) {
      info.value = null;
      return false;
    }
  }

  void _onState(PlayerState s) {
    if (s.processingState == ProcessingState.completed) {
      _next();
    } else if (s.playing != _lastPlaying) {
      _lastPlaying = s.playing;
      _publish();
    }
  }

  void _publish() {
    if (_list.isEmpty) return;
    final playing = _ap?.playing ?? false;
    info.value = BgInfo(_list[_i], _title(_list[_i]), playing);
    _chan.invokeMethod('bgStart', {
      'title': _title(_list[_i]),
      'playing': playing,
      'pos': (_ap?.position ?? Duration.zero).inMilliseconds,
      'dur': (_ap?.duration ?? Duration.zero).inMilliseconds,
      'speed': _ap?.speed ?? 1.0,
      'hasPrev': _i > 0,
      'hasNext': _i + 1 < _list.length,
    }).catchError((_) {});
  }

  /// Notification Previous / Next. Previous after 3 seconds starts the song again.
  Future<void> _skip(int d) async {
    final ap = _ap;
    if (ap == null) return;
    if (d < 0 && (ap.position > const Duration(seconds: 3) || _i == 0)) {
      await ap.seek(Duration.zero);
      _publish();
      return;
    }
    final n = _i + d;
    if (n < 0 || n >= _list.length) return;
    _i = n;
    try {
      await ap.setFilePath(_list[n]);
      await ap.seek(Duration.zero);
      unawaited(ap.play());
      _lastPlaying = true;
    } catch (_) {}
    _publish();
  }

  Future<void> toggle() async {
    final ap = _ap;
    if (ap == null) return;
    if (ap.playing) {
      await ap.pause();
    } else {
      unawaited(ap.play());
    }
    _lastPlaying = ap.playing;
    _publish();
  }

  Future<void> _next() async {
    final ap = _ap;
    if (ap == null) return;
    int? n;
    if (_repeat == 1) {
      n = _i;
    } else if (_i + 1 < _list.length) {
      n = _i + 1;
    } else if (_repeat == 2 && _list.length > 1) {
      n = 0;
    }
    if (n == null) {
      await ap.pause();
      _lastPlaying = false;
      _publish();
      return;
    }
    _i = n;
    try {
      await ap.setFilePath(_list[n]);
      await ap.seek(Duration.zero);
      unawaited(ap.play());
      _lastPlaying = true;
    } catch (_) {}
    _publish();
  }

  /// Stops the background player and tells where it was (null = not active).
  /// The notification is left to the caller.
  Future<BgResume?> take() async {
    final ap = _ap;
    if (ap == null || !active) return null;
    final r = BgResume(_list, _i, ap.position, ap.playing, _repeat);
    _sub?.cancel();
    _sub = null;
    try {
      await ap.stop();
    } catch (_) {}
    info.value = null;
    return r;
  }

  /// Stop for good (notification Stop button, mini bar close).
  Future<void> stop() async {
    await take();
    _chan.invokeMethod('bgStop').catchError((_) {});
  }
}
