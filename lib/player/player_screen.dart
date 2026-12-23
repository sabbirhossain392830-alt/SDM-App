import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import '../l10n.dart';
import '../link_intake.dart' show rootNavigatorKey;
import '../open_file.dart' show openExternal;
import 'bg_audio.dart';
import 'subtitles.dart';

const _chan = MethodChannel('drom/player');

const _videoExts = {
  'mp4', 'm4v', 'mkv', 'webm', 'avi', 'mov', '3gp', 'ts', 'flv', 'mpg', 'mpeg',
};
const _audioExts = {'mp3', 'm4a', 'aac', 'wav', 'flac', 'ogg', 'opus'};

String _ext(String p) {
  final d = p.lastIndexOf('.');
  return d < 0 ? '' : p.substring(d + 1).toLowerCase();
}

bool isPlayable(String path) =>
    _videoExts.contains(_ext(path)) || _audioExts.contains(_ext(path));

String _name(String p) => _unescape(p.substring(p.lastIndexOf('/') + 1));

/// Same as [_unescape], for other screens.
String cleanFileName(String s) => _unescape(s);

/// File names saved from web pages can carry &#x98f; style codes.
String _unescape(String s) {
  if (!s.contains('&')) return s;
  return s
      .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
        final v = int.tryParse(m[1]!, radix: 16);
        return v == null ? m[0]! : String.fromCharCode(v);
      })
      .replaceAllMapped(RegExp(r'&#([0-9]+);'), (m) {
        final v = int.tryParse(m[1]!);
        return v == null ? m[0]! : String.fromCharCode(v);
      })
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
}

/// Opens SDM's own player for [path] (with the other videos of its folder as
/// the playlist).
Future<void> playInSdm(String path) async {
  final nav = rootNavigatorKey.currentState;
  if (nav == null) return;
  await nav.push<void>(PageRouteBuilder(
    opaque: true,
    transitionDuration: const Duration(milliseconds: 260),
    reverseTransitionDuration: const Duration(milliseconds: 300),
    pageBuilder: (_, __, ___) => PlayerScreen(path: path),
    transitionsBuilder: (_, a, __, child) {
      final c = CurvedAnimation(
          parent: a, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
      return FadeTransition(
        opacity: c,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1).animate(c),
          child: child,
        ),
      );
    },
  ));
}

String _fmt(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, x = s % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(x)}' : '${two(m)}:${two(x)}';
}

int _natural(String a, String b) {
  final re = RegExp(r'(\d+)|(\D+)');
  final x = re.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final y = re.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final n1 = int.tryParse(x[i]), n2 = int.tryParse(y[i]);
    final c = (n1 != null && n2 != null)
        ? n1.compareTo(n2)
        : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

class PlayerScreen extends StatefulWidget {
  final String path;
  const PlayerScreen({super.key, required this.path});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

enum _Panel { audio, sub }

class _Hud {
  final IconData icon;
  final String text;
  final double? level; // 0..1: a vertical level bar at the screen edge
  final int side; // -1 left edge, 1 right edge (level bars)
  final String? sub; // second line: a big centred message (seeking)
  const _Hud(this.icon, this.text, {this.level, this.side = 0, this.sub});
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  List<String> _list = [];
  int _i = 0;
  VideoPlayerController? _c;
  SharedPreferences? _prefs;
  String? _err;
  bool _ui = true;
  bool _locked = false;
  bool _pip = false;
  bool _bgPlay = false; // keep playing when the app is left
  // When the app is left, the sound moves to a plain audio player (the video
  // surface is gone then) and comes back to the picture on return.
  bool _audioOff = false; // sound of the video switched off
  bool _moreRow = false; // extra round buttons next to rotate
  bool _showRemain = false; // seek bar end shows time left
  bool _handoff = false; // the sound is with BgAudio right now
  Future<bool>? _handoffF;
  bool _landscape = true;
  bool _ended = false;

  // two-finger zoom and move
  double _zoom = 1;
  Offset _pan = Offset.zero;
  final Map<int, Offset> _ptrs = {};
  bool _multi = false; // two fingers are (or were) on the screen
  double _pinchDist = 1, _pinchZoom = 1;
  Offset _pinchFocal = Offset.zero, _pinchPan = Offset.zero;

  int _repeat = 0; // 0 off, 1 this video, 2 whole list
  bool _muted = false;
  double _speed = 1;
  BoxFit _fit = BoxFit.contain;
  int _aspect = 0; // 0 fit, 1 16:9, 2 4:3, 3 zoom, 4 stretch, 5 original size
  Duration? _abA, _abB; // A-B repeat
  List<SubCue> _cues = const [];
  bool _subsOn = true;
  List<String> _subChoices = const [];
  List<EmbSub> _emb = const [];
  double _subSize = 17;
  double _subSpeed = 100; // subtitle timing, percent
  int _subColor = 0; // 0 white, 1 yellow, 2 cyan, 3 green
  int _subBg = 1; // 0 none (outline), 1 soft box, 2 solid box
  double _subLift = 0; // extra distance from the bottom edge

  static const _subColors = [
    Colors.white,
    Color(0xFFFFEB3B),
    Color(0xFF4DD0E1),
    Color(0xFF8BE28B),
  ];

  void _saveSubStyle() {
    final p = _prefs;
    if (p == null) return;
    p.setDouble('sub_size', _subSize);
    p.setInt('sub_color', _subColor);
    p.setInt('sub_bg', _subBg);
    p.setDouble('sub_lift', _subLift);
  }

  List<dynamic> _tracks = const []; // audio tracks of the file
  Timer? _sleepT;
  DateTime? _sleepAt;
  _Panel? _panel;
  String? _subFile;
  int _subOffsetMs = 0;
  double? _dragV; // seek bar being dragged (ms)
  Timer? _hideT, _saveT, _hudT;
  final ValueNotifier<_Hud?> _hud = ValueNotifier(null);
  double _bright = 0.5, _vol = 0.5;
  double _seekStartMs = 0, _seekTargetMs = 0;
  double _dragDx = 0;
  bool _seeking = false;
  int _loadId = 0;

  /// Songs always keep playing in the background; videos when it is switched on.
  bool get _bgOn => _bgPlay || _isAudio;

  void _bgSync() {
    if (_handoff) return; // BgAudio keeps its own notification
    final c = _c;
    if (!_bgOn || c == null || _list.isEmpty) {
      _chan.invokeMethod('bgStop').catchError((_) {});
      return;
    }
    var t = _name(_list[_i]);
    final dot = t.lastIndexOf('.');
    if (dot > 0) t = t.substring(0, dot);
    _chan.invokeMethod('bgStart', {
      'title': t,
      'playing': c.value.isPlaying,
      'pos': c.value.position.inMilliseconds,
      'dur': c.value.duration.inMilliseconds,
      'speed': _speed,
      'hasPrev': _i > 0,
      'hasNext': _i + 1 < _list.length,
    }).catchError((_) {});
  }

  /// App left while playing: the sound moves to the background player.
  Future<void> _toBackground() async {
    final c = _c;
    if (c == null || _handoff || !c.value.isPlaying) return;
    final pos = c.value.position;
    _handoff = true;
    await c.pause();
    _handoffF = BgAudio.instance.start(
        list: _list, index: _i, pos: pos, speed: _speed, repeat: _repeat);
  }

  /// Back in the app: the sound moves back to the picture.
  Future<void> _fromBackground() async {
    if (!_handoff) return;
    try {
      await _handoffF;
    } catch (_) {}
    _handoff = false;
    final r = await BgAudio.instance.take();
    if (r == null || !mounted) {
      _bgSync();
      return;
    }
    try {
      if (r.index != _i) {
        await _prefs?.setInt('pos:${r.path}', r.pos.inMilliseconds);
        await _load(r.index);
        if (!r.playing) await _c?.pause();
      } else {
        final c = _c;
        if (c != null) {
          await c.seekTo(r.pos);
          if (r.playing) await c.play();
        }
      }
    } catch (_) {
      await _prefs?.setInt('pos:${r.path}', r.pos.inMilliseconds);
      await _load(r.index);
    }
    if (mounted) setState(() {});
    _bgSync();
  }

  Future<void> _shot() async {
    final c = _c;
    if (c == null || _list.isEmpty) return;
    bool ok = false;
    try {
      ok = (await _chan.invokeMethod<bool>('frame', {
            'path': _list[_i],
            'ms': c.value.position.inMilliseconds,
          })) ??
          false;
    } catch (_) {}
    _showHud(ok ? Icons.check_circle_outline_rounded : Icons.error_outline_rounded,
        tr(ok ? 'Screenshot saved' : 'Could not save screenshot'));
  }

  void _toggleBg() {
    setState(() => _bgPlay = !_bgPlay);
    _prefs?.setBool('bg_play', _bgPlay);
    _showHud(Icons.headphones_rounded,
        tr(_bgPlay ? 'Plays in background' : 'Background play off'));
    _bgSync();
  }

  bool get _isAudio => _audioExts.contains(_ext(_list.isEmpty ? widget.path : _list[_i]));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    final bg = BgAudio.instance;
    bg.fg = (a) {
      if (!mounted) return;
      if (a == 'toggle') {
        _playPause();
        _bgSync();
      } else if (a == 'noisy') {
        if (_c?.value.isPlaying ?? false) {
          _playPause();
          _bgSync();
        }
      } else if (a == 'next') {
        if (_i + 1 < _list.length) _load(_i + 1);
      } else if (a == 'prev') {
        final c = _c;
        if (c != null &&
            (_i == 0 || c.value.position > const Duration(seconds: 3))) {
          c.seekTo(Duration.zero);
          _bgSync();
        } else if (_i > 0) {
          _load(_i - 1);
        }
      } else if (a.startsWith('seek:')) {
        _c?.seekTo(Duration(milliseconds: int.tryParse(a.substring(5)) ?? 0));
        _bgSync();
      } else if (a == 'stop') {
        _bgPlay = false;
        _c?.pause();
        setState(() {});
      }
    };
    bg.onPip = (v) {
      if (!mounted) return;
      setState(() {
        _pip = v;
        if (!v) _ui = true;
      });
    };
    _init();
  }

  Future<void> _init() async {
    _prefs = await SharedPreferences.getInstance();
    _bgPlay = _prefs?.getBool('bg_play') ?? false;
    _subSize = _prefs?.getDouble('sub_size') ?? 17;
    _subColor = (_prefs?.getInt('sub_color') ?? 0).clamp(0, 3);
    _subBg = (_prefs?.getInt('sub_bg') ?? 1).clamp(0, 2);
    _subLift = (_prefs?.getDouble('sub_lift') ?? 0).clamp(0.0, 200.0);
    // opened again while it plays in the background: carry on from there
    final bgr = await BgAudio.instance.take();
    if (bgr != null && bgr.path == widget.path) {
      await _prefs?.setInt('pos:${bgr.path}', bgr.pos.inMilliseconds);
    }
    _list = _siblings(widget.path);
    _i = _list.indexOf(widget.path);
    if (_i < 0) {
      _list = [widget.path];
      _i = 0;
    }
    try {
      _bright = ((await _chan.invokeMethod<double>('getBrightness')) ?? 0.5)
          .clamp(0.02, 1.0);
      _vol = ((await _chan.invokeMethod<double>('getVolume')) ?? 0.5)
          .clamp(0.0, 1.0);
    } catch (_) {}
    await _load(_i);
    _saveT = Timer.periodic(const Duration(seconds: 5), (_) {
      _savePos();
      if (_bgOn && !_handoff && (_c?.value.isPlaying ?? false)) _bgSync();
    });
  }

  List<String> _siblings(String path) {
    try {
      final dir = File(path).parent;
      final files = dir
          .listSync()
          .whereType<File>()
          .map((f) => f.path)
          .where((p) => isPlayable(p) && _isAudio == _audioExts.contains(_ext(p)))
          .toList()
        ..sort((a, b) => _natural(_name(a), _name(b)));
      return files.length > 300 ? [path] : files;
    } catch (_) {
      return [path];
    }
  }

  Future<void> _load(int index) async {
    final id = ++_loadId;
    await _savePos();
    if (!mounted || id != _loadId) return;
    final old = _c;
    old?.removeListener(_onTick);
    setState(() {
      _i = index;
      _c = null;
      _err = null;
      _ended = false;
      _abA = null;
      _abB = null;
      _zoom = 1;
      _pan = Offset.zero;
      _cues = const [];
      _emb = const [];
      _tracks = const [];
      _subOffsetMs = 0;
    });
    old?.dispose();
    final path = _list[index];
    // subtitles are looked for while the video starts, not after it
    final subFilesF = findSubtitleFiles(path);
    final c = VideoPlayerController.file(File(path),
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: false));
    try {
      await c.initialize();
    } catch (e) {
      await c.dispose();
      if (mounted && id == _loadId) setState(() => _err = e.toString());
      return;
    }
    if (!mounted || id != _loadId) {
      await c.dispose();
      return;
    }
    // continue where the person stopped last time
    final saved = _prefs?.getInt('pos:$path') ?? 0;
    final dur = c.value.duration.inMilliseconds;
    // seek, speed and volume together (sound level follows the phone's volume)
    await Future.wait([
      if (saved > 3000 && dur > 0 && saved < dur - 8000)
        c.seekTo(Duration(milliseconds: saved)),
      c.setPlaybackSpeed(_speed),
      c.setVolume(1),
    ]);
    c.addListener(_onTick);
    await c.play();
    _loadTracks(c);
    _chan.invokeMethod('keepOn', true).catchError((_) {});
    final wide = c.value.aspectRatio >= 1 && !_isAudio;
    _landscape = wide;
    _applyOrientation();
    if (!mounted || id != _loadId) {
      // left the player (or picked another video) while this one was starting
      c.removeListener(_onTick);
      await c.dispose();
      return;
    }
    setState(() => _c = c);
    _kickHide();
    _bgSync();
    subFilesF.then((files) async {
      if (!mounted || id != _loadId) return;
      final best = bestSubtitleFor(path, files);
      final cues = best == null ? const <SubCue>[] : await readSubtitleFile(best);
      if (mounted && id == _loadId) {
        setState(() {
          _subChoices = files;
          _cues = cues;
          _subFile = cues.isEmpty ? null : best;
        });
      }
    });
    // subtitles stored inside the video file: the tracks show up at once, their
    // lines fill in while the file is read (the watched part first)
    readEmbeddedSubs(path,
        startFrac: dur > 0 && saved > 3000 ? (saved / dur).clamp(0.0, 1.0) : 0.0,
        onMore: () {
      if (mounted && id == _loadId && _panel == _Panel.sub) setState(() {});
    }).then((emb) {
      if (!mounted || id != _loadId || emb.isEmpty) return;
      setState(() {
        _emb = emb;
        if (_cues.isEmpty) {
          _cues = emb.first.cues;
          _subFile = 'emb:0';
          _subsOn = true;
        }
      });
    });
  }

  /// Asks the player which sound tracks (languages) the file holds.
  Future<void> _loadTracks(VideoPlayerController c) async {
    try {
      final t = List<dynamic>.from(await c.getAudioTracks());
      if (mounted) setState(() => _tracks = t);
    } catch (_) {
      if (mounted) setState(() => _tracks = const []);
    }
  }

  Future<void> _pickTrack(dynamic t) async {
    final c = _c;
    if (c == null) return;
    try {
      await c.selectAudioTrack(t.id as String);
      await _loadTracks(c);
      _showHud(Icons.music_note_rounded, _trackName(t, 0));
    } catch (_) {
      _showHud(Icons.error_outline_rounded, tr('This sound track cannot be selected'));
    }
  }

  static const _langs = {
    'bn': 'Bangla', 'ben': 'Bangla', 'hi': 'Hindi', 'hin': 'Hindi',
    'en': 'English', 'eng': 'English', 'ur': 'Urdu', 'urd': 'Urdu',
    'ta': 'Tamil', 'tam': 'Tamil', 'te': 'Telugu', 'tel': 'Telugu',
    'ml': 'Malayalam', 'mal': 'Malayalam', 'kn': 'Kannada', 'kan': 'Kannada',
    'pa': 'Punjabi', 'pan': 'Punjabi', 'mr': 'Marathi', 'mar': 'Marathi',
    'ar': 'Arabic', 'ara': 'Arabic', 'ja': 'Japanese', 'jpn': 'Japanese',
    'ko': 'Korean', 'kor': 'Korean', 'zh': 'Chinese', 'zho': 'Chinese',
    'chi': 'Chinese', 'es': 'Spanish', 'spa': 'Spanish', 'fr': 'French',
    'fra': 'French', 'fre': 'French', 'de': 'German', 'deu': 'German',
    'ger': 'German', 'ru': 'Russian', 'rus': 'Russian', 'tr': 'Turkish',
    'tur': 'Turkish', 'th': 'Thai', 'tha': 'Thai', 'id': 'Indonesian',
    'ind': 'Indonesian', 'pt': 'Portuguese', 'por': 'Portuguese',
    'it': 'Italian', 'ita': 'Italian', 'ne': 'Nepali', 'nep': 'Nepali',
  };

  /// Only the language of a sound track ("Hindi", "English"): no site names,
  /// codecs or brackets.
  String _trackName(dynamic t, int index) {
    String? v(dynamic x) {
      final y = x?.toString().trim();
      return (y == null || y.isEmpty || y == 'und' || y == 'null') ? null : y;
    }

    final lang = v(t.language);
    final label = v(t.label);
    if (lang != null) {
      final n = _langs[lang.toLowerCase().split('-').first];
      if (n != null) return n;
    }
    if (label != null) {
      final low = label.toLowerCase();
      for (final n in _langs.values.toSet()) {
        if (low.contains(n.toLowerCase())) return n;
      }
      var first = label.split(RegExp(r'[|\[\(]')).first;
      first = first
          .replaceAll(
              RegExp(r'\S+\.(com|net|one|org|tv|info|xyz|me|cc)\S*',
                  caseSensitive: false),
              '')
          .trim();
      if (first.isNotEmpty) return first;
    }
    if (lang != null) return lang;
    return '${tr('Audio')} ${index + 1}';
  }

  /// Names for the list; the same language twice becomes "Hindi 1", "Hindi 2".
  List<String> _trackNames() {
    final base = [for (var i = 0; i < _tracks.length; i++) _trackName(_tracks[i], i)];
    final seen = <String, int>{};
    return [
      for (final n in base)
        base.where((x) => x == n).length > 1
            ? '$n ${seen[n] = (seen[n] ?? 0) + 1}'
            : n
    ];
  }

  void _setSleep(int minutes) {
    _sleepT?.cancel();
    if (minutes <= 0) {
      _sleepAt = null;
      _showHud(Icons.timer_off_outlined, tr('Sleep timer off'));
    } else {
      _sleepAt = DateTime.now().add(Duration(minutes: minutes));
      _sleepT = Timer(Duration(minutes: minutes), () {
        _c?.pause();
        _sleepAt = null;
        if (mounted) setState(() {});
      });
      _showHud(Icons.bedtime_outlined, '$minutes ${tr('min')}');
    }
    setState(() {});
  }

  Future<void> _pickSleep() async {
    final m = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(tr('Sleep timer')),
        children: [
          for (final x in const [0, 15, 30, 45, 60, 90])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, x),
              child: Text(x == 0 ? tr('Off') : '$x ${tr('min')}'),
            ),
        ],
      ),
    );
    if (m != null) _setSleep(m);
  }

  void _showInfo() {
    final c = _c;
    final path = _list[_i];
    String size = '';
    try {
      final b = File(path).lengthSync();
      size = b > 1 << 30
          ? '${(b / (1 << 30)).toStringAsFixed(2)} GB'
          : '${(b / (1 << 20)).toStringAsFixed(1)} MB';
    } catch (_) {}
    final v = c?.value;
    final rows = <(String, String)>[
      (tr('Name'), _name(path)),
      (tr('Folder'), path.substring(0, path.lastIndexOf('/'))),
      if (size.isNotEmpty) (tr('Size'), size),
      if (v != null && v.size.width > 0)
        (tr('Resolution'), '${v.size.width.toInt()} × ${v.size.height.toInt()}'),
      if (v != null) (tr('Length'), _fmt(v.duration)),
      if (_tracks.isNotEmpty) (tr('Audio'), '${_tracks.length}'),
    ];
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Video info')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final r in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text.rich(TextSpan(children: [
                    TextSpan(
                        text: '${r.$1}: ',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    TextSpan(text: r.$2),
                  ])),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('Close'))),
        ],
      ),
    );
  }

  void _applyOrientation() {
    if (_isAudio) {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    } else if (_landscape) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    }
  }

  void _onTick() {
    final c = _c;
    if (c == null) return;
    final v = c.value;
    if (v.hasError && _err == null) {
      setState(() => _err = v.errorDescription ?? 'error');
      return;
    }
    if (_abA != null && _abB != null && v.position >= _abB!) {
      c.seekTo(_abA!);
    }
    final done = v.duration > Duration.zero &&
        v.position >= v.duration - const Duration(milliseconds: 300) &&
        !v.isPlaying;
    if (done && !_ended) {
      _ended = true;
      _prefs?.remove('pos:${_list[_i]}');
      if (_repeat == 1) {
        _ended = false;
        _c?.seekTo(Duration.zero);
        _c?.play();
      } else if (_i + 1 < _list.length) {
        _load(_i + 1);
      } else if (_repeat == 2 && _list.length > 1) {
        _load(0);
      } else {
        setState(() => _ui = true);
      }
    }
  }

  Future<void> _savePos() async {
    final c = _c;
    final p = _prefs;
    if (c == null || p == null || _i >= _list.length) return;
    final v = c.value;
    if (!v.isInitialized) return;
    final key = 'pos:${_list[_i]}';
    final pos = v.position.inMilliseconds;
    final dur = v.duration.inMilliseconds;
    if (pos < 3000 || (dur > 0 && pos > dur - 8000)) {
      await p.remove(key);
    } else {
      await p.setInt(key, pos);
    }
  }

  // ------------------------------------------------------------ controls

  void _kickHide() {
    _hideT?.cancel();
    if (_isAudio) return;
    _hideT = Timer(const Duration(seconds: 4), () {
      if (mounted && _panel == null && (_c?.value.isPlaying ?? false)) {
        setState(() => _ui = false);
      }
    });
  }

  void _toggleUi() {
    setState(() => _ui = !_ui);
    if (_ui) _kickHide();
  }

  void _showHud(IconData icon, String text,
      {double? level, int side = 0, String? sub}) {
    _hud.value = _Hud(icon, text, level: level, side: side, sub: sub);
    _hudT?.cancel();
    _hudT = Timer(const Duration(milliseconds: 900), () => _hud.value = null);
  }

  Duration? _seekTarget; // where the quick taps are heading
  DateTime _seekAt = DateTime(0);
  int _seekAcc = 0; // seconds jumped by the taps in a row
  DateTime _scrubAt = DateTime(0);

  /// Quick repeated taps add up (+10, +20, +30 s) and each one starts from
  /// where the last one was heading, not from the still-moving position.
  Future<void> _seekBy(int seconds) async {
    final c = _c;
    if (c == null) return;
    final now = DateTime.now();
    final chain = _seekTarget != null &&
        now.difference(_seekAt).inMilliseconds < 900 &&
        (_seekAcc > 0) == (seconds > 0);
    final dur = c.value.duration;
    var t = (chain ? _seekTarget! : c.value.position) + Duration(seconds: seconds);
    if (t < Duration.zero) t = Duration.zero;
    if (t > dur) t = dur;
    _seekAcc = chain ? _seekAcc + seconds : seconds;
    _seekTarget = t;
    _seekAt = now;
    _showHud(seconds > 0 ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
        '${_seekAcc > 0 ? '+' : ''}$_seekAcc s');
    await c.seekTo(t);
  }

  bool _ppBusy = false;

  Future<void> _playPause() async {
    final c = _c;
    if (c == null || _ppBusy) return;
    _ppBusy = true;
    try {
      if (c.value.isPlaying) {
        await c.pause();
      } else {
        if (_ended) {
          _ended = false;
          await c.seekTo(Duration.zero);
        }
        await c.play();
        _kickHide();
      }
    } catch (_) {
    } finally {
      _ppBusy = false;
    }
    if (mounted) setState(() {});
    _bgSync();
  }

  Future<void> _setSpeed(double s) async {
    _speed = s;
    await _c?.setPlaybackSpeed(s);
    if (mounted) setState(() {});
  }

  void _cycleFit() {
    setState(() {
      _zoom = 1;
      _pan = Offset.zero;
      _aspect = (_aspect + 1) % 6;
      switch (_aspect) {
        case 0:
          _fit = BoxFit.contain;
          _showHud(Icons.fit_screen_rounded, tr('Fit'));
        case 1:
          _fit = BoxFit.contain;
          _showHud(Icons.crop_16_9_rounded, '16:9');
        case 2:
          _fit = BoxFit.contain;
          _showHud(Icons.crop_5_4_rounded, '4:3');
        case 3:
          _fit = BoxFit.cover;
          _showHud(Icons.zoom_out_map_rounded, tr('Zoom'));
        case 4:
          _fit = BoxFit.fill;
          _showHud(Icons.aspect_ratio_rounded, tr('Stretch'));
        default:
          _fit = BoxFit.scaleDown;
          _showHud(Icons.photo_size_select_actual_rounded, '100%');
      }
    });
  }

  void _abRepeat() {
    final c = _c;
    if (c == null) return;
    setState(() {
      if (_abA == null) {
        _abA = c.value.position;
        _showHud(Icons.repeat_rounded, 'A  ${_fmt(_abA!)}');
      } else if (_abB == null) {
        if (c.value.position <= _abA!) {
          _abA = c.value.position;
          _showHud(Icons.repeat_rounded, 'A  ${_fmt(_abA!)}');
        } else {
          _abB = c.value.position;
          _showHud(Icons.repeat_rounded,
              'A–B  ${_fmt(_abA!)} – ${_fmt(_abB!)}');
        }
      } else {
        _abA = null;
        _abB = null;
        _showHud(Icons.repeat_rounded, tr('A-B repeat off'));
      }
    });
  }

  void _rotate() {
    setState(() => _landscape = !_landscape);
    _applyOrientation();
  }

  Future<void> _enterPip() async {
    setState(() {
      _pip = true;
      _ui = false;
    });
    bool ok = false;
    try {
      ok = (await _chan.invokeMethod<bool>('pip')) ?? false;
    } catch (_) {}
    if (!ok && mounted) {
      setState(() {
        _pip = false;
        _ui = true;
      });
      _showHud(Icons.picture_in_picture_alt_rounded,
          tr('Picture in picture is not available'));
    }
  }

  Future<void> _external() async {
    await _c?.pause();
    await openExternal(_list[_i]);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _savePos();
      if (!_pip && state == AppLifecycleState.paused) {
        if (_bgOn) {
          _toBackground();
        } else {
          _c?.pause();
        }
      }
    } else if (state == AppLifecycleState.resumed) {
      _fromBackground();
    }
  }

  @override
  void dispose() {
    _savePos();
    WidgetsBinding.instance.removeObserver(this);
    _hideT?.cancel();
    _saveT?.cancel();
    _hudT?.cancel();
    _sleepT?.cancel();
    BgAudio.instance.fg = null;
    BgAudio.instance.onPip = null;
    final cc = _c;
    if (!_handoff) {
      if (_bgOn && cc != null && cc.value.isPlaying && _list.isNotEmpty) {
        // Back pressed while playing: the sound carries on in the background
        BgAudio.instance.start(
            list: _list,
            index: _i,
            pos: cc.value.position,
            speed: _speed,
            repeat: _repeat);
      } else {
        _chan.invokeMethod('bgStop').catchError((_) {});
      }
    }
    _chan.invokeMethod('keepOn', false).catchError((_) {});
    _chan.invokeMethod('setBrightness', -1.0).catchError((_) {});
    cancelEmbeddedScan();
    _c?.removeListener(_onTick);
    _c?.dispose();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ------------------------------------------------------------- gestures

  void _vertDrag(DragUpdateDetails d, Size size) {
    final left = _dragFromLeft;
    final delta = -d.delta.dy / (size.height * 0.7);
    if (left) {
      _bright = (_bright + delta).clamp(0.02, 1.0);
      _chan.invokeMethod('setBrightness', _bright).catchError((_) {});
      _showHud(
          _bright < 0.34
              ? Icons.brightness_low_rounded
              : _bright < 0.67
                  ? Icons.brightness_medium_rounded
                  : Icons.brightness_high_rounded,
          '${(_bright * 100).round()}%',
          level: _bright,
          side: -1);
    } else {
      _vol = (_vol + delta).clamp(0.0, 1.0);
      _chan.invokeMethod('setVolume', _vol).catchError((_) {});
      _showHud(
          _vol == 0
              ? Icons.volume_off_rounded
              : _vol < 0.5
                  ? Icons.volume_down_rounded
                  : Icons.volume_up_rounded,
          '${(_vol * 100).round()}%',
          level: _vol,
          side: 1);
    }
  }

  bool _dragFromLeft = true;

  void _horzStart() {
    final c = _c;
    if (c == null) return;
    _seeking = true;
    _dragDx = 0;
    _seekStartMs = c.value.position.inMilliseconds.toDouble();
    _seekTargetMs = _seekStartMs;
  }

  void _horzUpdate(DragUpdateDetails d, Size size) {
    final c = _c;
    if (c == null || !_seeking) return;
    _dragDx += d.delta.dx;
    final dur = c.value.duration.inMilliseconds.toDouble();
    // a swipe across the whole screen moves two minutes
    _seekTargetMs =
        (_seekStartMs + _dragDx / size.width * 120000).clamp(0.0, dur);
    final diff = ((_seekTargetMs - _seekStartMs) / 1000).round();
    _showHud(diff >= 0 ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
        _fmt(Duration(milliseconds: _seekTargetMs.round())),
        sub: '${diff >= 0 ? '+' : ''}$diff s');
  }

  void _horzEnd() {
    if (_seeking) {
      _seeking = false;
      _c?.seekTo(Duration(milliseconds: _seekTargetMs.round()));
    }
  }

  bool _left = false;

  /// Back was pressed: bring the phone's own look back at once (portrait, bars
  /// visible, normal brightness) while the player fades out, instead of
  /// flipping everything in one jump after the fade has finished.
  void _leaving() {
    if (_left) return;
    _left = true;
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _chan.invokeMethod('setBrightness', -1.0).catchError((_) {});
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_locked && _panel == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _leaving();
          return;
        }
        if (_locked) {
          _showHud(Icons.lock_rounded, tr('Unlock first'));
        } else if (_panel != null) {
          setState(() => _panel = null);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: LayoutBuilder(builder: (context, box) {
          final size = Size(box.maxWidth, box.maxHeight);
          return Stack(
            fit: StackFit.expand,
            children: [
              _surface(size),
              if (_err == null && _c != null && !_pip) _subtitle(size),
              if (_err == null && !_pip) _gestures(size),
              if (_c == null && _err == null)
                const Center(child: CircularProgressIndicator()),
              if (_err != null) _errorView(),
              if (!_pip && _err == null) _hudView(),
              if (!_pip && _err == null) _controls(),
              if (!_pip && _err == null && _panel != null) _panelView(),
            ],
          );
        }),
      ),
    );
  }

  Widget _surface(Size size) {
    final c = _c;
    if (c == null || !c.value.isInitialized) return const SizedBox.expand();
    if (_isAudio) {
      return Container(
        color: const Color(0xFF0B1220),
        alignment: Alignment.center,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.music_note_rounded, size: 110, color: Color(0xFF8B5CF6)),
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(_name(_list[_i]),
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
          ),
        ]),
      );
    }
    final v = c.value.size;
    return ClipRect(
      child: SizedBox.expand(
        child: Transform.translate(
          offset: _pan,
          child: Transform.scale(
            scale: _zoom,
            child: FittedBox(
              fit: _fit,
              child: SizedBox(
                  width: _aspect == 1
                      ? 16000
                      : _aspect == 2
                          ? 4000
                          : (v.width <= 0 ? size.width : v.width),
                  height: _aspect == 1
                      ? 9000
                      : _aspect == 2
                          ? 3000
                          : (v.height <= 0 ? size.height : v.height),
                  child: VideoPlayer(c)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _subtitle(Size size) {
    final c = _c!;
    if (_cues.isEmpty || !_subsOn) return const SizedBox.shrink();
    return Positioned(
      left: 24,
      right: 24,
      bottom: (_ui ? 96 : 28) + _subLift,
      child: ValueListenableBuilder<VideoPlayerValue>(
        valueListenable: c,
        builder: (_, v, __) {
          final t = cueAt(_cues,
              ((v.position.inMilliseconds - _subOffsetMs) * _subSpeed / 100).round());
          if (t == null) return const SizedBox.shrink();
          return Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: _subBg == 0
                    ? Colors.transparent
                    : Colors.black.withValues(alpha: _subBg == 1 ? 0.55 : 0.92),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(t,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: _subColors[_subColor],
                      fontSize: _subSize,
                      height: 1.3,
                      fontWeight:
                          _subBg == 0 ? FontWeight.w600 : FontWeight.w500,
                      // no box: a dark edge keeps the text readable
                      shadows: _subBg == 0
                          ? const [
                              Shadow(color: Colors.black, blurRadius: 3),
                              Shadow(
                                  color: Colors.black,
                                  blurRadius: 6,
                                  offset: Offset(1, 1)),
                            ]
                          : null)),
            ),
          );
        },
      ),
    );
  }

  /// The first finger went down in the left / right side strips: there a drag
  /// changes brightness / volume, even when the picture is zoomed in.
  bool _edge = false;

  void _ptrDown(PointerDownEvent e, Size size) {
    if (_locked || _isAudio) return;
    _ptrs[e.pointer] = e.position;
    if (_ptrs.length == 1) {
      final x = e.position.dx;
      _edge = x < size.width * 0.3 || x > size.width * 0.7;
    }
    if (_ptrs.length == 2) {
      final p = _ptrs.values.toList();
      _multi = true;
      _seeking = false; // a seek swipe started by the first finger is dropped
      _pinchDist = (p[0] - p[1]).distance.clamp(1.0, 100000.0);
      _pinchZoom = _zoom;
      _pinchFocal = (p[0] + p[1]) / 2;
      _pinchPan = _pan;
    }
  }

  void _ptrMove(PointerMoveEvent e, Size size) {
    if (!_ptrs.containsKey(e.pointer)) return;
    _ptrs[e.pointer] = e.position;
    if (!_multi || _ptrs.length < 2) {
      // one finger on a zoomed picture moves the picture
      if (!_multi && _ptrs.length == 1 && _zoom > 1.01 && !_edge) {
        final mx = size.width * (_zoom - 1) / 2 + size.width * 0.2,
            my = size.height * (_zoom - 1) / 2 + size.height * 0.2;
        final pan = _pan + e.delta;
        setState(() => _pan = Offset(pan.dx.clamp(-mx, mx), pan.dy.clamp(-my, my)));
      }
      return;
    }
    final p = _ptrs.values.toList();
    final dist = (p[0] - p[1]).distance;
    final focal = (p[0] + p[1]) / 2;
    var z = (_pinchZoom * dist / _pinchDist).clamp(1.0, 10.0);
    // the point under the fingers stays under the fingers
    final c = Offset(size.width / 2, size.height / 2);
    final p0 = (_pinchFocal - c - _pinchPan) / _pinchZoom;
    var pan = focal - c - p0 * z;
    final mx = size.width * (z - 1) / 2 + size.width * 0.2,
        my = size.height * (z - 1) / 2 + size.height * 0.2;
    pan = Offset(pan.dx.clamp(-mx, mx), pan.dy.clamp(-my, my));
    setState(() {
      _zoom = z;
      _pan = z <= 1.0 ? Offset.zero : pan;
    });
    _showHud(Icons.zoom_in_rounded, '${(z * 100).round()}%');
  }

  void _ptrUp(PointerEvent e) {
    _ptrs.remove(e.pointer);
    if (_ptrs.isEmpty) {
      _multi = false;
      // nearly back to normal: snap to exactly 1x
      if (_zoom > 1.0 && _zoom < 1.08) {
        setState(() {
          _zoom = 1;
          _pan = Offset.zero;
        });
      }
    }
  }

  void _resetZoom() {
    setState(() {
      _zoom = 1;
      _pan = Offset.zero;
    });
    _showHud(Icons.zoom_out_rounded, '100%');
  }

  Widget _gestures(Size size) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) => _ptrDown(e, size),
      onPointerMove: (e) => _ptrMove(e, size),
      onPointerUp: _ptrUp,
      onPointerCancel: _ptrUp,
      child: _detector(size),
    );
  }

  Widget _detector(Size size) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _toggleUi,
      onDoubleTapDown: (d) => _lastTapX = d.localPosition.dx,
      onDoubleTap: () {
        if (_locked || _isAudio) return;
        final x = _lastTapX;
        if (x < size.width / 3) {
          _seekBy(-10);
        } else if (x > size.width * 2 / 3) {
          _seekBy(10);
        } else if (_zoom > 1.01) {
          // zoomed in: a double tap in the middle brings the picture back
          setState(() {
            _zoom = 1;
            _pan = Offset.zero;
          });
          _showHud(Icons.zoom_out_rounded, '1x');
        } else {
          _playPause();
        }
      },
      onLongPressStart: (_) {
        if (_locked || _multi) return;
        _c?.setPlaybackSpeed(2);
        _showHud(Icons.speed_rounded, '2x');
      },
      onLongPressEnd: (_) => _c?.setPlaybackSpeed(_speed),
      onVerticalDragStart: (d) {
        if (_locked || _isAudio || (_zoom > 1.01 && !_edge)) return;
        _dragFromLeft = d.localPosition.dx < size.width / 2;
      },
      onVerticalDragUpdate: (d) {
        if (_locked || _isAudio || _multi || (_zoom > 1.01 && !_edge)) return;
        _vertDrag(d, size);
      },
      onHorizontalDragStart: (_) {
        if (!_locked && _zoom <= 1.01) _horzStart();
      },
      onHorizontalDragUpdate: (d) {
        if (!_locked && !_multi && _zoom <= 1.01) _horzUpdate(d, size);
      },
      onHorizontalDragEnd: (_) => _horzEnd(),
    );
  }

  double _lastTapX = 0;

  _Hud? _lastHud;

  Widget _hudView() => IgnorePointer(
        child: ValueListenableBuilder<_Hud?>(
          valueListenable: _hud,
          builder: (_, h, __) {
            if (h != null) _lastHud = h;
            final s = h ?? _lastHud; // keeps its look while it fades out
            Widget body = const SizedBox.shrink();
            var al = Alignment.center;
            if (s != null) {
              const acc = Color(0xFF4DA3FF);
              if (s.level != null) {
                // shown on the side opposite to the finger, so the finger
                // never covers it: volume (right side) -> left, brightness
                // (left side) -> right
                al = s.side > 0 ? Alignment.centerLeft : Alignment.centerRight;
                body = Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 30),
                  child: Container(
                    width: 52,
                    height: 160,
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    // no dark box: only the bar, number and icon, with a soft
                    // shadow so they stay readable on any picture
                    child: Column(children: [
                      Text(s.text,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              shadows: [
                                Shadow(color: Colors.black87, blurRadius: 6)
                              ],
                              fontFeatures: [FontFeature.tabularFigures()])),
                      const SizedBox(height: 8),
                      Expanded(
                        child: Container(
                          width: 8,
                          decoration: BoxDecoration(
                              color: Colors.white38,
                              borderRadius: BorderRadius.circular(4),
                              boxShadow: const [
                                BoxShadow(color: Colors.black54, blurRadius: 6)
                              ]),
                          alignment: Alignment.bottomCenter,
                          // the bar glides to the new level
                          child: TweenAnimationBuilder<double>(
                            tween: Tween(end: s.level!.clamp(0.0, 1.0)),
                            duration: const Duration(milliseconds: 140),
                            curve: Curves.easeOutCubic,
                            builder: (_, v, __) => FractionallySizedBox(
                              heightFactor: v,
                              child: Container(
                                decoration: BoxDecoration(
                                    color: acc,
                                    borderRadius: BorderRadius.circular(4)),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        transitionBuilder: (c, a) => ScaleTransition(
                            scale: CurvedAnimation(
                                parent: a, curve: Curves.easeOutBack),
                            child: FadeTransition(opacity: a, child: c)),
                        child: Icon(s.icon,
                            key: ValueKey(s.icon.codePoint),
                            color: Colors.white,
                            shadows: const [
                              Shadow(color: Colors.black87, blurRadius: 6)
                            ],
                            size: 24),
                      ),
                    ]),
                  ),
                );
              } else if (s.sub != null) {
                body = Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
                  decoration: BoxDecoration(
                    color: const Color(0xB8000000),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(s.icon, color: Colors.white, size: 30),
                    const SizedBox(height: 4),
                    Text(s.text,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 34,
                            fontWeight: FontWeight.w700,
                            fontFeatures: [FontFeature.tabularFigures()])),
                    Text(s.sub!,
                        style: const TextStyle(
                            color: acc,
                            fontSize: 18,
                            fontWeight: FontWeight.w700)),
                  ]),
                );
              } else {
                body = Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(s.icon, color: Colors.white),
                    const SizedBox(width: 10),
                    Text(s.text,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w600)),
                  ]),
                );
              }
            }
            return AnimatedOpacity(
              duration: const Duration(milliseconds: 160),
              opacity: h == null ? 0 : 1,
              child: AnimatedScale(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutBack,
                scale: h == null ? 0.88 : 1,
                child: Align(alignment: al, child: body),
              ),
            );
          },
        ),
      );

  Widget _errorView() => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline_rounded,
                color: Colors.white70, size: 54),
            const SizedBox(height: 12),
            Text(tr('SDM player cannot play this file'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 16)),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _external,
              icon: const Icon(Icons.open_in_new_rounded),
              label: Text(tr('Open in another player')),
            ),
            TextButton(
              onPressed: () => Navigator.maybePop(context),
              child: Text(tr('Close'), style: const TextStyle(color: Colors.white70)),
            ),
          ]),
        ),
      );

  Widget _controls() {
    final c = _c;
    final visible = _ui && _panel == null;
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 200),
        opacity: visible ? 1 : 0,
        child: _locked ? _lockedOverlay() : _fullControls(c),
      ),
    );
  }

  Widget _lockedOverlay() => SafeArea(
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 16),
            child: IconButton.filledTonal(
              icon: const Icon(Icons.lock_rounded),
              onPressed: () {
                setState(() => _locked = false);
                _kickHide();
              },
            ),
          ),
        ),
      );

  Widget _icon(IconData i, VoidCallback? f, {double size = 26, String? tip}) =>
      IconButton(
        tooltip: tip,
        iconSize: size,
        color: Colors.white,
        disabledColor: Colors.white24,
        icon: Icon(i),
        onPressed: f == null
            ? null
            : () {
                f();
                _kickHide();
              },
      );

  Widget _fullControls(VideoPlayerController? c) {
    Widget plain(IconData i, VoidCallback? f, {double size = 28}) => IconButton(
          iconSize: size,
          color: Colors.white,
          disabledColor: Colors.white24,
          icon: Icon(i),
          onPressed: f == null
              ? null
              : () {
                  f();
                  _kickHide();
                },
        );
    Widget round(IconData i, VoidCallback f,
            {bool on = false, bool small = false}) =>
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Material(
            color: on
                ? const Color(0xFF6FA3FF).withValues(alpha: 0.85)
                : Colors.black.withValues(alpha: 0.38),
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () {
                f();
                _kickHide();
              },
              child: Padding(
                padding: EdgeInsets.all(small ? 7 : 11),
                child: Icon(i, color: Colors.white, size: small ? 20 : 25),
              ),
            ),
          ),
        );
    return Stack(children: [
      // top: back, name, subtitles, audio, more  (+ a small row under it)
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.black87, Colors.transparent],
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                plain(Icons.arrow_back_rounded, () => Navigator.maybePop(context)),
                Expanded(
                  child: Text(_list.isEmpty ? '' : _name(_list[_i]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w500)),
                ),
                if (!_isAudio)
                  plain(Icons.music_note_rounded,
                      () => setState(() => _panel = _Panel.audio)),
                if (!_isAudio)
                  plain(Icons.subtitles_rounded,
                      () => setState(() => _panel = _Panel.sub)),
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
                  onSelected: (v) {
                    switch (v) {
                      case 'ext':
                        _external();
                      case 'info':
                        _showInfo();
                      case 'sleep':
                        _pickSleep();
                      case 'ab':
                        _abRepeat();
                      case 'repeat':
                        setState(() => _repeat = (_repeat + 1) % 3);
                        _showHud(Icons.repeat_rounded,
                            tr(const ['Repeat off', 'Repeat this one', 'Repeat all'][_repeat]));
                      case 'mute':
                        setState(() => _muted = !_muted);
                        _c?.setVolume(_muted ? 0 : 1);
                        _showHud(
                            _muted
                                ? Icons.volume_off_rounded
                                : Icons.volume_up_rounded,
                            tr(_muted ? 'Mute' : 'Unmute'));
                      case 'share':
                        Share.shareXFiles([XFile(_list[_i])]);
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                        value: 'sleep',
                        child: Text(_sleepAt == null
                            ? tr('Sleep timer')
                            : '${tr('Sleep timer')} · ${_sleepAt!.difference(DateTime.now()).inMinutes + 1} ${tr('min')}')),
                    PopupMenuItem(
                        value: 'ab',
                        child: Text(_abA == null
                            ? tr('A-B repeat: set start')
                            : _abB == null
                                ? tr('A-B repeat: set end')
                                : tr('A-B repeat: turn off'))),
                    PopupMenuItem(
                        value: 'repeat',
                        child: Text(
                            '${tr('Repeat')}: ${tr(const ['Repeat off', 'Repeat this one', 'Repeat all'][_repeat])}')),
                    PopupMenuItem(value: 'share', child: Text(tr('Share'))),
                    PopupMenuItem(value: 'info', child: Text(tr('Video info'))),
                    PopupMenuItem(
                        value: 'ext', child: Text(tr('Open in another player'))),
                  ],
                ),
              ]),
              Padding(
                padding: const EdgeInsets.only(left: 8, top: 2),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      PopupMenuButton<String>(
                        tooltip: tr('Speed'),
                        onSelected: (v) => _setSpeed(double.parse(v)),
                        itemBuilder: (_) => [
                          for (final x in const [
                            0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0
                          ])
                            CheckedPopupMenuItem<String>(
                                value: '$x',
                                checked: _speed == x,
                                child: Text('${x}x')),
                        ],
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          child: Text(
                              '${_speed == _speed.roundToDouble() ? _speed.toInt() : _speed}X',
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700)),
                        ),
                      ),
                      if (!_isAudio) round(Icons.photo_camera_outlined, _shot),
                      if (!_isAudio)
                        round(Icons.headphones_rounded, _toggleBg,
                            on: _bgPlay),
                      if (!_isAudio) round(Icons.screen_rotation_rounded, _rotate),
                      round(
                          _moreRow
                              ? Icons.chevron_left_rounded
                              : Icons.chevron_right_rounded,
                          () => setState(() => _moreRow = !_moreRow),
                          small: true),
                      if (_moreRow) ...[
                        round(Icons.replay_10_rounded, () => _seekBy(-10)),
                        round(Icons.forward_10_rounded, () => _seekBy(10)),
                        round(Icons.repeat_rounded, _abRepeat,
                            on: _abA != null),
                        round(Icons.bedtime_outlined, _pickSleep,
                            on: _sleepAt != null),
                      ],
                    ]),
                  ),
                ),
              ),
            ]),
            ),
          ),
        ),
      ),
      // bottom: seek bar, then lock | previous play next | fit, picture-in-picture
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [Colors.black87, Colors.transparent],
            ),
          ),
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (c != null) _seekBar(c),
              SizedBox(
                height: 64,
                child: Stack(alignment: Alignment.center, children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: plain(
                        Icons.lock_open_rounded,
                        () => setState(() {
                              _locked = true;
                              _ui = false;
                            }),
                        size: 26),
                  ),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    plain(Icons.skip_previous_rounded,
                        _i > 0 ? () => _load(_i - 1) : null, size: 38),
                    const SizedBox(width: 22),
                    IconButton.filledTonal(
                      iconSize: 44,
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.white.withValues(alpha: 0.18),
                        foregroundColor: Colors.white,
                        fixedSize: const Size(68, 68),
                      ),
                      // follows the player itself, so the picture of the
                      // button is always right, also after a quick tap
                      icon: c == null
                          ? const Icon(Icons.play_arrow_rounded)
                          : ValueListenableBuilder<VideoPlayerValue>(
                              valueListenable: c,
                              builder: (_, v, __) => Icon(v.isPlaying
                                  ? Icons.pause_rounded
                                  : (_ended
                                      ? Icons.replay_rounded
                                      : Icons.play_arrow_rounded)),
                            ),
                      onPressed: _playPause,
                    ),
                    const SizedBox(width: 22),
                    plain(Icons.skip_next_rounded,
                        _i + 1 < _list.length ? () => _load(_i + 1) : null,
                        size: 38),
                  ]),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (!_isAudio) plain(Icons.aspect_ratio_rounded, _cycleFit, size: 26),
                      if (!_isAudio)
                        plain(Icons.picture_in_picture_alt_rounded, _enterPip,
                            size: 26),
                    ]),
                  ),
                ]),
              ),
            ]),
          ),
        ),
      ),
    ]);
  }

  // ------------------------------------------------- side panel (audio / subtitles)

  bool _styleOpen = false; // subtitle look settings shown under the list

  Widget _panelView() {
    final w = MediaQuery.sizeOf(context).width;
    const acc = Color(0xFF4DA3FF);
    const ring = Color(0xFF5B6B9A);
    Widget head(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(8, 20, 8, 12),
          child: Text(t,
              style: const TextStyle(
                  color: Colors.white, fontSize: 28, fontWeight: FontWeight.w700)),
        );
    Widget mark(bool on, bool box) => AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: box ? BoxShape.rectangle : BoxShape.circle,
            borderRadius: box ? BorderRadius.circular(6) : null,
            color: box && on ? acc : Colors.transparent,
            border: Border.all(color: on ? acc : ring, width: 2.4),
          ),
          child: box
              ? (on
                  ? const Icon(Icons.check_rounded, size: 20, color: Colors.black)
                  : null)
              : (on
                  ? Center(
                      child: Container(
                          width: 14,
                          height: 14,
                          decoration: const BoxDecoration(
                              color: acc, shape: BoxShape.circle)))
                  : null),
        );
    Widget row(String t, bool on, VoidCallback? f, {bool box = false}) => InkWell(
          onTap: f,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 15),
            child: Row(children: [
              mark(on, box),
              const SizedBox(width: 20),
              Expanded(
                  child: Text(t,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 19,
                          fontWeight: on ? FontWeight.w600 : FontWeight.w400))),
            ]),
          ),
        );
    Widget action(String t, VoidCallback? f, {IconData? icon, IconData? trail}) =>
        InkWell(
          onTap: f,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 20),
            child: Row(children: [
              if (icon != null) ...[
                Icon(icon, color: Colors.white70, size: 24),
                const SizedBox(width: 16),
              ],
              Expanded(
                  child: Text(t,
                      style: const TextStyle(color: Colors.white, fontSize: 19))),
              if (trail != null) Icon(trail, color: Colors.white54, size: 26),
            ]),
          ),
        );
    Widget line() => Container(
        height: 1,
        margin: const EdgeInsets.symmetric(vertical: 10),
        color: Colors.white12);
    Widget round(IconData i, VoidCallback f) => Material(
          color: const Color(0xFF262B30),
          shape: const CircleBorder(),
          child: InkResponse(
            onTap: f,
            customBorder: const CircleBorder(),
            child: SizedBox(
                width: 54,
                height: 54,
                child: Icon(i, color: Colors.white, size: 28)),
          ),
        );
    Widget stepper(String label, String value, VoidCallback minus, VoidCallback plus) =>
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(children: [
            Expanded(
                child: Text(label,
                    style: const TextStyle(color: Colors.white, fontSize: 19))),
            round(Icons.remove_rounded, minus),
            Container(
              width: 112,
              height: 50,
              alignment: Alignment.center,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                  color: const Color(0xFF1C2126),
                  borderRadius: BorderRadius.circular(8)),
              child: Text(value,
                  style: const TextStyle(color: Colors.white, fontSize: 20)),
            ),
            round(Icons.add_rounded, plus),
          ]),
        );
    final audio = _panel == _Panel.audio;
    final children = <Widget>[
      if (audio) ...[
        head(tr('Audio track')),
        if (_tracks.isEmpty)
          row(tr('Default audio track'), !_audioOff, () {
            setState(() => _audioOff = false);
            _c?.setVolume(1);
          })
        else
          for (final e in _trackNames().asMap().entries)
            row(e.value, !_audioOff && _tracks[e.key].isSelected == true, () {
              setState(() => _audioOff = false);
              _c?.setVolume(1);
              _pickTrack(_tracks[e.key]);
            }),
        row(tr('Disable'), _audioOff, () {
          setState(() => _audioOff = true);
          _c?.setVolume(0);
        }),
        line(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(children: [
            Icon(_vol == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                color: Colors.white),
            Expanded(
              child: Slider(
                value: _vol,
                activeColor: acc,
                onChanged: (x) {
                  setState(() => _vol = x);
                  _chan.invokeMethod('setVolume', x).catchError((_) {});
                },
              ),
            ),
            SizedBox(
              width: 48,
              child: Text('${(_vol * 100).round()}%',
                  textAlign: TextAlign.end,
                  style: const TextStyle(color: Colors.white, fontSize: 16)),
            ),
          ]),
        ),
        line(),
        action(tr('Open in another player'), () {
          setState(() => _panel = null);
          _external();
        }, icon: Icons.open_in_new_rounded),
      ] else ...[
        head(tr('Subtitle')),
        for (final f in _subChoices)
          row(_name(f), _subsOn && _cues.isNotEmpty && _subFile == f, () async {
            if (_subsOn && _subFile == f) {
              setState(() => _subsOn = false); // tap the ticked one: off
              return;
            }
            final cues = await readSubtitleFile(f);
            if (!mounted) return;
            setState(() {
              if (cues.isNotEmpty) {
                _cues = cues;
                _subFile = f;
                _subsOn = true;
              }
            });
            if (cues.isEmpty) {
              _showHud(Icons.subtitles_off_rounded, tr('Could not read this subtitle'));
            }
          }, box: true),
        for (var i = 0; i < _emb.length; i++)
          row(_emb[i].label, _subsOn && _subFile == 'emb:$i', () {
            setState(() {
              if (_subsOn && _subFile == 'emb:$i') {
                _subsOn = false;
              } else {
                _cues = _emb[i].cues;
                _subFile = 'emb:$i';
                _subsOn = true;
              }
            });
          }, box: true),
        if (_subChoices.isEmpty && _emb.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            child: Text(
                tr('No subtitle found. Put an .srt or .vtt file with the same name next to the video.'),
                style: const TextStyle(color: Colors.white60, fontSize: 15)),
          ),
        line(),
        stepper(
            tr('Synchronization'),
            '${(_subOffsetMs / 1000).toStringAsFixed(1)}s',
            () => setState(() => _subOffsetMs -= 100),
            () => setState(() => _subOffsetMs += 100)),
        stepper(
            tr('Speed'),
            '${_subSpeed.toStringAsFixed(1)}%',
            () => setState(() => _subSpeed = (_subSpeed - 0.5).clamp(50.0, 150.0)),
            () => setState(() => _subSpeed = (_subSpeed + 0.5).clamp(50.0, 150.0))),
        action(tr('Style'), () => setState(() => _styleOpen = !_styleOpen),
            trail: _styleOpen
                ? Icons.expand_less_rounded
                : Icons.expand_more_rounded),
        if (_styleOpen) ...[
          stepper(tr('Size'), '${_subSize.round()}', () {
            setState(() => _subSize = (_subSize - 2).clamp(11, 40));
            _saveSubStyle();
          }, () {
            setState(() => _subSize = (_subSize + 2).clamp(11, 40));
            _saveSubStyle();
          }),
          stepper(tr('Position'), '${(_subLift / 10).round()}', () {
            setState(() => _subLift = (_subLift - 20).clamp(0.0, 200.0));
            _saveSubStyle();
          }, () {
            setState(() => _subLift = (_subLift + 20).clamp(0.0, 200.0));
            _saveSubStyle();
          }),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
            child: Text(tr('Text colour'),
                style: const TextStyle(color: Colors.white, fontSize: 19)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(children: [
              for (var i = 0; i < _subColors.length; i++)
                GestureDetector(
                  onTap: () {
                    setState(() => _subColor = i);
                    _saveSubStyle();
                  },
                  child: Container(
                    width: 44,
                    height: 44,
                    margin: const EdgeInsets.only(right: 12, top: 4, bottom: 4),
                    decoration: BoxDecoration(
                      color: _subColors[i],
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: _subColor == i ? acc : Colors.white24,
                          width: _subColor == i ? 3 : 1),
                    ),
                  ),
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 6),
            child: Text(tr('Background'),
                style: const TextStyle(color: Colors.white, fontSize: 19)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(spacing: 8, children: [
              for (final e in [(0, 'None'), (1, 'Soft'), (2, 'Solid')])
                ChoiceChip(
                  label: Text(tr(e.$2)),
                  selected: _subBg == e.$1,
                  onSelected: (_) {
                    setState(() => _subBg = e.$1);
                    _saveSubStyle();
                  },
                ),
            ]),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () {
                setState(() {
                  _subSize = 17;
                  _subColor = 0;
                  _subBg = 1;
                  _subLift = 0;
                  _subOffsetMs = 0;
                  _subSpeed = 100;
                });
                _saveSubStyle();
              },
              icon: const Icon(Icons.restart_alt_rounded),
              label: Text(tr('Reset')),
            ),
          ),
        ],
      ],
    ];
    final pw = w > 700 ? (w * 0.42).clamp(380.0, 560.0) : w * 0.88;
    return Stack(children: [
      Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _panel = null),
          child: Container(color: Colors.black26),
        ),
      ),
      Positioned(
        right: 0,
        top: 0,
        bottom: 0,
        width: pw + 60,
        child: DecoratedBox(
          // the picture fades into the panel, no hard box
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Color(0x00000000), Color(0xD9000000), Color(0xF2000000)],
              stops: [0, 0.3, 1],
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.only(left: 60),
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                children: children,
              ),
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _seekBar(VideoPlayerController c) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: c,
      builder: (_, v, __) {
        final dur = v.duration.inMilliseconds.toDouble();
        final pos = (_dragV ?? v.position.inMilliseconds.toDouble())
            .clamp(0.0, dur <= 0 ? 1.0 : dur);
        double buffered = 0;
        if (v.buffered.isNotEmpty) {
          buffered = v.buffered.last.end.inMilliseconds.toDouble();
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(children: [
            Text(_fmt(Duration(milliseconds: pos.round())),
                style: const TextStyle(color: Colors.white, fontSize: 12.5)),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                  secondaryActiveTrackColor: Colors.white30,
                ),
                child: Slider(
                  value: pos,
                  secondaryTrackValue:
                      dur <= 0 ? null : buffered.clamp(0.0, dur),
                  min: 0,
                  max: dur <= 0 ? 1 : dur,
                  onChangeStart: (_) => _hideT?.cancel(),
                  onChanged: (x) {
                    setState(() => _dragV = x);
                    _showHud(Icons.timer_outlined,
                        _fmt(Duration(milliseconds: x.round())));
                    // the picture follows the finger while it moves
                    final n = DateTime.now();
                    if (n.difference(_scrubAt).inMilliseconds > 180) {
                      _scrubAt = n;
                      c.seekTo(Duration(milliseconds: x.round()));
                    }
                  },
                  onChangeEnd: (x) {
                    c.seekTo(Duration(milliseconds: x.round()));
                    setState(() => _dragV = null);
                    _kickHide();
                  },
                ),
              ),
            ),
            GestureDetector(
              onTap: () {
                setState(() => _showRemain = !_showRemain);
                _kickHide();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                    _showRemain
                        ? '-${_fmt(Duration(milliseconds: (dur - pos).round().clamp(0, 1 << 40)))}'
                        : _fmt(v.duration),
                    style: const TextStyle(color: Colors.white, fontSize: 12.5)),
              ),
            ),
          ]),
        );
      },
    );
  }
}
