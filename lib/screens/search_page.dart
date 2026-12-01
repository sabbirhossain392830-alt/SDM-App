import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../browser/browser_controller.dart';
import '../l10n.dart';

/// Opens the full-screen search page, sliding up from the bottom.
Future<void> openSearchPage(
  BuildContext context, {
  String initial = '',
  required Future<void> Function(String text) onGo,
  required void Function(String url) onSite,
  required VoidCallback onAdd,
  required void Function(Shortcut) onRemove,
}) {
  return Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
    opaque: true,
    transitionDuration: const Duration(milliseconds: 380),
    reverseTransitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (_, __, ___) => SearchPage(
      initial: initial,
      onGo: onGo,
      onSite: onSite,
      onAdd: onAdd,
      onRemove: onRemove,
    ),
    transitionsBuilder: (_, anim, __, child) {
      final curved = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic);
      return SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero)
            .animate(curved),
        child: FadeTransition(opacity: curved, child: child),
      );
    },
  ));
}

class SearchPage extends StatefulWidget {
  final String initial;
  final Future<void> Function(String text) onGo;
  final void Function(String url) onSite;
  final VoidCallback onAdd;
  final void Function(Shortcut) onRemove;
  const SearchPage({
    super.key,
    required this.initial,
    required this.onGo,
    required this.onSite,
    required this.onAdd,
    required this.onRemove,
  });

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final TextEditingController _c =
      TextEditingController(text: widget.initial);
  final _b = BrowserController.instance;

  static const _hot = ['Top hits', 'Taylor Swift', 'BTS', 'Blackpink'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final s in _b.shortcuts) {
        _b.ensureIcon(s.url);
      }
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _go(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop();
    await widget.onGo(t);
  }

  void _site(String url) {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop();
    widget.onSite(url);
  }

  Widget _logo(Uint8List? icon, String name, Color accent) {
    final letter = Text(name.isEmpty ? '?' : name[0].toUpperCase(),
        style:
            TextStyle(fontWeight: FontWeight.w800, fontSize: 24, color: accent));
    if (icon == null) return letter;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Image.memory(icon,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.high,
          errorBuilder: (_, __, ___) => letter),
    );
  }

  Widget _tile(Widget child, String label,
      {VoidCallback? onTap,
      VoidCallback? onLong,
      bool logo = false,
      Color? bg}) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      onLongPress: onLong,
      child: SizedBox(
        width: 76,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 56,
            height: 56,
            alignment: Alignment.center,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: bg ??
                  (logo ? Colors.white : cs.onSurface.withValues(alpha: 0.08)),
              shape: BoxShape.circle,
            ),
            child: child,
          ),
          const SizedBox(height: 8),
          Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
        ]),
      ),
    );
  }

  Widget _siteTile(Shortcut sc, Color accent) => _tile(
        _logo(_b.iconFor(sc.url), sc.name, accent),
        sc.name,
        logo: _b.iconFor(sc.url) != null,
        onTap: () => _site(sc.url),
        onLong: () => widget.onRemove(sc),
      );

  /// "View all": every site in a sheet, with the Add shortcut button inside.
  void _viewAll(Color accent) {
    FocusManager.instance.primaryFocus?.unfocus();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => ListenableBuilder(
        listenable: _b,
        builder: (ctx, _) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.7),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const T('View sites',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 4,
                    runSpacing: 16,
                    children: [
                      for (final sc in _b.shortcuts) _siteTile(sc, accent),
                      _tile(Icon(Icons.add_rounded, color: accent, size: 28),
                          tr('Add shortcut'), onTap: () {
                        Navigator.pop(ctx);
                        widget.onAdd();
                      }),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final accent = dark ? const Color(0xFF6FA3FF) : const Color(0xFF4A5BE0);
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: _b,
          builder: (context, _) {
            final sites = _b.shortcuts.take(4).toList();
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                Container(
                  height: 58,
                  decoration: BoxDecoration(
                    color: cs.onSurface.withValues(alpha: dark ? 0.1 : 0.06),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    Expanded(
                      child: TextField(
                        controller: _c,
                        autofocus: true,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.search,
                        onSubmitted: _go,
                        style: const TextStyle(fontSize: 17),
                        decoration: InputDecoration(
                          hintText: tr('Search to download'),
                          filled: false,
                          isDense: true,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                        ),
                      ),
                    ),
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _c,
                      builder: (_, v, __) => v.text.isEmpty
                          ? const SizedBox(width: 8)
                          : IconButton(
                              icon: const Icon(Icons.close_rounded),
                              onPressed: _c.clear),
                    ),
                  ]),
                ),
                const SizedBox(height: 28),
                T('Hot searches',
                    style: TextStyle(fontSize: 15, color: cs.onSurfaceVariant)),
                const SizedBox(height: 14),
                Wrap(spacing: 10, runSpacing: 10, children: [
                  for (final h in _hot)
                    ActionChip(
                      label: Text(h == 'Top hits' ? tr(h) : h,
                          style: const TextStyle(fontSize: 15)),
                      shape: const StadiumBorder(),
                      side: BorderSide.none,
                      backgroundColor:
                          cs.onSurface.withValues(alpha: dark ? 0.1 : 0.06),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      onPressed: () => _go(h),
                    ),
                ]),
                const SizedBox(height: 30),
                T('View sites',
                    style: TextStyle(fontSize: 15, color: cs.onSurfaceVariant)),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final sc in sites) _siteTile(sc, accent),
                    _tile(
                        const Icon(Icons.more_horiz_rounded,
                            color: Colors.white, size: 30),
                        tr('View all'),
                        onTap: () => _viewAll(accent),
                        bg: const Color(0xFFFFC928)),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
