import 'package:flutter/material.dart';

/// Faint, tilted icons of the apps SDM downloads from, behind the home page.
/// Each app appears once. Drawn with built-in icons, so it adds nothing to
/// the app size.
class HomeBackdrop extends StatelessWidget {
  const HomeBackdrop({super.key});

  // x as a fraction of the screen width, y in dp, tilt in radians
  static final List<_Ic> _icons = [
    _Ic(const Color(0xFF1877F2), 0.04, 18, -0.25, text: 'f'),
    _Ic(const Color(0xFFFF0000), 0.37, -8, 0.20, icon: Icons.play_arrow_rounded),
    _Ic(const Color(0xFFD62976), 0.70, 20, -0.20, icon: Icons.photo_camera_outlined),
    _Ic(const Color(0xFF25D366), -0.05, 128, 0.22,
        icon: Icons.chat_bubble_outline_rounded),
    _Ic(const Color(0xFF2B2B2B), 0.31, 116, -0.18, icon: Icons.music_note_rounded),
    _Ic(const Color(0xFF2AABEE), 0.64, 130, 0.20, icon: Icons.send_rounded),
    _Ic(const Color(0xFFE60023), 0.91, 14, 0.18, text: 'P'),
  ];

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final dark = Theme.of(context).brightness == Brightness.dark;
    const tile = 88.0;
    return IgnorePointer(
      child: SizedBox(
        width: size.width,
        height: 260,
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.white, Colors.white, Colors.transparent],
            stops: [0, 0.55, 1],
          ).createShader(r),
          child: Opacity(
            opacity: dark ? 0.065 : 0.05,
            child: Stack(clipBehavior: Clip.hardEdge, children: [
              for (final ic in _icons)
                Positioned(
                  left: ic.x * size.width,
                  top: ic.y,
                  child: Transform.rotate(
                    angle: ic.tilt,
                    child: Container(
                      width: tile,
                      height: tile,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: ic.color,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: ic.icon != null
                          ? Icon(ic.icon, color: Colors.white, size: 50)
                          : Text(ic.text!,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 50,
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
  final double x, y, tilt;
  final IconData? icon;
  final String? text;
  const _Ic(this.color, this.x, this.y, this.tilt, {this.icon, this.text});
}
