import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../browser/browser_controller.dart';
import '../browser/browser_screen.dart';
import '../download_manager.dart';
import '../l10n.dart';
import '../player/bg_audio.dart';
import '../player/player_screen.dart' show playInSdm;
import 'app_settings_screen.dart';
import 'home_screen.dart';

/// The app's main screen: three tabs at the bottom.
/// Download (logo + search box), Play (speed card, filters, downloads), Settings.
class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell>
    with SingleTickerProviderStateMixin {
  int _i = 0;

  /// The browser fades and rises into place when it opens (search, a site
  /// shortcut, a link), instead of popping up all at once.
  late final AnimationController _reveal = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 340),
      value: 1);
  late final Animation<double> _revealCurve =
      CurvedAnimation(parent: _reveal, curve: Curves.easeOutCubic);

  void _onBrowserVisible() {
    if (_browser.visible.value) _reveal.forward(from: 0);
  }

  @override
  void initState() {
    super.initState();
    _browser.visible.addListener(_onBrowserVisible);
  }

  @override
  void dispose() {
    _browser.visible.removeListener(_onBrowserVisible);
    _reveal.dispose();
    super.dispose();
  }

  final _browser = BrowserController.instance;
  bool _browserBuilt = false; // built the first time it is opened, then kept
  final GlobalKey<NavigatorState> _settingsNav = GlobalKey<NavigatorState>();

  bool _askedFiles = false;

  /// The browser was on screen when the person moved to Play / Settings, so
  /// the Download tab takes them straight back to the same page.
  bool _resumeBrowser = false;

  /// Play tab opened without "all files access": ask for it (once per start),
  /// then list the videos, songs and zip files downloaded earlier.
  Future<void> _askFilesAccess() async {
    final dm = DownloadManager.instance;
    if (_askedFiles || await dm.hasAllFilesAccess() || !mounted) return;
    _askedFiles = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.folder_open_rounded),
        title: const T('Allow access'),
        content: const T(
            'Allow access to all files to see the videos, songs and zip files you downloaded before'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const T('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const T('Allow')),
        ],
      ),
    );
    if (ok != true) return;
    if (await dm.askAllFilesAccess()) {
      final n = await dm.importExisting();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(n > 0
              ? (L10n.instance.isBn ? '$n টি ফাইল পাওয়া গেছে' : '$n files found')
              : tr('No earlier downloads found'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final accent = dark ? const Color(0xFF6FA3FF) : const Color(0xFF4A5BE0);
    Widget dest(IconData icon, String label) => NavigationDestination(
          icon: Icon(icon, color: cs.outline),
          selectedIcon: Icon(icon, color: accent),
          label: tr(label),
        );
    return ValueListenableBuilder<bool>(
      valueListenable: _browser.visible,
      builder: (context, showBrowser, _) {
        if (showBrowser) _browserBuilt = true;
        return PopScope(
          canPop: _i == 0 && !showBrowser,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop || showBrowser) return; // the browser handles its own back
            // inside a settings page: go back one page first
            final n = _settingsNav.currentState;
            if (_i == 2 && n != null && n.canPop()) {
              n.pop();
            } else {
              setState(() => _i = 0);
            }
          },
          child: Scaffold(
            resizeToAvoidBottomInset: false,
            body: IndexedStack(
              index: showBrowser ? 3 : _i,
              children: [
                const HomeScreen(tab: true),
                const HomeScreen(library: true),
                // its own navigator: settings pages open inside the tab, so
                // the bottom bar stays
                Navigator(
                  key: _settingsNav,
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => const AppSettingsScreen()),
                ),
                if (_browserBuilt)
                  FadeTransition(
                    opacity: _revealCurve,
                    child: SlideTransition(
                      position: Tween<Offset>(
                              begin: const Offset(0, 0.035), end: Offset.zero)
                          .animate(_revealCurve),
                      child: const BrowserScreen(),
                    ),
                  )
                else
                  const SizedBox.shrink(),
              ],
            ),
            bottomNavigationBar: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _miniPlayer(cs, dark),
                NavigationBarTheme(
              data: NavigationBarThemeData(
                height: 68,
                indicatorColor: Colors.transparent,
                backgroundColor: dark ? const Color(0xFF141414) : null,
                labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
                      fontSize: 12.5,
                      fontWeight: s.contains(WidgetState.selected)
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color:
                          s.contains(WidgetState.selected) ? accent : cs.outline,
                    )),
              ),
              child: ListenableBuilder(
                listenable: _browser,
                builder: (context, _) => NavigationBar(
                selectedIndex: showBrowser ? 0 : _i,
                onDestinationSelected: (v) {
                  HapticFeedback.selectionClick();
                  // Download tab again: back to the page that was open, like
                  // reopening a tab in Chrome
                  if (v == 0 &&
                      !showBrowser &&
                      _browser.hasOpenPage &&
                      (_i == 0 || _resumeBrowser)) {
                    _resumeBrowser = false;
                    setState(() => _i = 0);
                    _browser.openScreen();
                    return;
                  }
                  _resumeBrowser = showBrowser && v != 0;
                  _browser.closeScreen();
                  setState(() => _i = v);
                  if (v == 1) _askFilesAccess();
                },
                destinations: [
                  // a dot on the icon while a page is open in the browser
                  NavigationDestination(
                    icon: Badge(
                      smallSize: 9,
                      backgroundColor: accent,
                      isLabelVisible: _browser.hasOpenPage && !showBrowser,
                      child: Icon(Icons.search_rounded, color: cs.outline),
                    ),
                    selectedIcon: Badge(
                      smallSize: 9,
                      backgroundColor: accent,
                      isLabelVisible: _browser.hasOpenPage && !showBrowser,
                      child: Icon(Icons.search_rounded, color: accent),
                    ),
                    label: tr('Download'),
                  ),
                  dest(Icons.play_circle_outline_rounded, 'Play'),
                  dest(Icons.settings_outlined, 'Settings'),
                ],
              ),
              ),
            ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Small bar above the tabs while a song / video plays in the background.
  Widget _miniPlayer(ColorScheme cs, bool dark) {
    return ValueListenableBuilder<BgInfo?>(
      valueListenable: BgAudio.instance.info,
      builder: (context, b, _) {
        return AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.bottomCenter,
          child: b == null
              ? const SizedBox(width: double.infinity)
              : Material(
                  color: dark ? const Color(0xFF1B2030) : cs.primaryContainer,
                  child: InkWell(
                    onTap: () => playInSdm(b.path),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                      child: Row(children: [
                        Icon(Icons.headphones_rounded,
                            color: dark
                                ? const Color(0xFF6FA3FF)
                                : cs.onPrimaryContainer),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(b.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700)),
                              Text(tr('Playing in background'),
                                  style: TextStyle(
                                      fontSize: 11.5, color: cs.outline)),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(b.playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded),
                          onPressed: () => BgAudio.instance.toggle(),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => BgAudio.instance.stop(),
                        ),
                      ]),
                    ),
                  ),
                ),
        );
      },
    );
  }
}
