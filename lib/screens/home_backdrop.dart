import 'package:flutter/material.dart';

/// Faint tilted app icons behind the home page, each shown once: only the
/// apps and file types SDM really downloads. They fade out towards the middle
/// of the screen. Built-in icons, so it adds nothing to the app size.
class HomeBackdrop extends StatelessWidget {
  const HomeBackdrop({super.key});

  // centre x (share of the width), centre y (dp), tilt (degrees)
  static final List<_Ic> _icons = [
    _Ic(const Color(0xFFFF0000), 0.12, 62, -14, icon: Icons.play_arrow_rounded),
    _Ic(const Color(0xFF1877F2), 0.40, 44, 10, text: 'f'),
    _Ic(const Color(0xFFD62976), 0.68, 70, -9, icon: Icons.photo_camera_outlined),
    _Ic(const Color(0xFF2B2B2B), 0.91, 46, 14, icon: Icons.music_note_rounded),
    _Ic(const Color(0xFF25D366), 0.22, 168, 11,
        icon: Icons.chat_bubble_outline_rounded),
    _Ic(const Color(0xFF7C4DFF), 0.52, 150, -8, icon: Icons.headphones_rounded),
    _Ic(const Color(0xFF2AABEE), 0.82, 172, 12, icon: Icons.send_rounded),
    _Ic(const Color(0xFF00ACC1), 0.04, 262, -12, icon: Icons.link_rounded),
    _Ic(const Color(0xFFFF9800), 0.96, 268, -10, icon: Icons.download_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final dark = Theme.of(context).brightness == Brightness.dark;
    const tile = 78.0;
    final h = size.height * 0.5;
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
            stops: [0, 0.5, 1],
          ).createShader(r),
          child: Opacity(
            opacity: dark ? 0.085 : 0.065,
            child: Stack(clipBehavior: Clip.hardEdge, children: [
              for (final ic in _icons)
                Positioned(
                  left: ic.x * size.width - tile / 2,
                  top: ic.y - tile / 2,
                  child: Transform.rotate(
                    angle: ic.deg * 3.14159265 / 180,
                    child: Container(
                      width: tile,
                      height: tile,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: ic.color,
                        borderRadius: BorderRadius.circular(22),
                      ),
                      child: ic.icon != null
                          ? Icon(ic.icon, color: Colors.white, size: 44)
                          : Text(ic.text!,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 46,
                                  fontWeight: FontWeight.w800,
                                  height: 1)),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Ic {
  final Color color;
  final double x, y, deg;
  final IconData? icon;
  final String? text;
  _Ic(this.color, this.x, this.y, this.deg, {this.icon, this.text});
}
