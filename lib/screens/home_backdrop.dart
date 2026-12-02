import 'package:flutter/material.dart';

/// Faint, small, tilted app icons behind the home page (like a wallpaper that
/// fades out towards the middle of the screen). Drawn with built-in icons, so
/// it adds nothing to the app size.
class HomeBackdrop extends StatelessWidget {
  const HomeBackdrop({super.key});

  static const double _tile = 54, _step = 70, _angle = -0.31;

  static final List<_Ic> _icons = [
    _Ic(const Color(0xFF1877F2), text: 'f'),
    _Ic(const Color(0xFFFF0000), icon: Icons.play_arrow_rounded),
    _Ic(const Color(0xFF222222), icon: Icons.music_note_rounded),
    _Ic(const Color(0xFF25D366), icon: Icons.chat_bubble_outline_rounded),
    _Ic(const Color(0xFFD62976), icon: Icons.photo_camera_outlined),
    _Ic(const Color(0xFF2AABEE), icon: Icons.send_rounded),
    _Ic(const Color(0xFF111111), icon: Icons.close_rounded),
    _Ic(const Color(0xFF7C4DFF), icon: Icons.headphones_rounded),
    _Ic(const Color(0xFFFF9800), icon: Icons.download_rounded),
    _Ic(const Color(0xFFE60023), text: 'P'),
    _Ic(const Color(0xFF8D6E63), icon: Icons.folder_zip_outlined),
    _Ic(const Color(0xFF00ACC1), icon: Icons.link_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final h = size.height * 0.5;
    final gw = size.width + 320, gh = h + 320;
    final cols = (gw / _step).ceil() + 1, rows = (gh / _step).ceil() + 1;
    final tiles = <Widget>[];
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        final ic = _icons[(r * 5 + c) % _icons.length];
        tiles.add(Positioned(
          left: c * _step + (r.isOdd ? _step / 2 : 0) - 40,
          top: r * _step - 40,
          child: Container(
            width: _tile,
            height: _tile,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: ic.color,
              borderRadius: BorderRadius.circular(15),
            ),
            child: ic.icon != null
                ? Icon(ic.icon, color: Colors.white, size: 28)
                : Text(ic.text!,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                        height: 1)),
          ),
        ));
      }
    }
    return IgnorePointer(
      child: SizedBox(
        width: size.width,
        height: h,
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.white, Colors.white, Colors.transparent],
            stops: [0, 0.4, 1],
          ).createShader(r),
          child: ClipRect(
            child: OverflowBox(
              maxWidth: gw,
              maxHeight: gh,
              child: Transform.rotate(
                angle: _angle,
                child: Opacity(
                  opacity: dark ? 0.09 : 0.07,
                  child: SizedBox(
                      width: gw, height: gh, child: Stack(children: tiles)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Ic {
  final Color color;
  final IconData? icon;
  final String? text;
  _Ic(this.color, {this.icon, this.text});
}
