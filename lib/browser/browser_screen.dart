import 'site_info.dart';
import 'tabs_grid.dart';
import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../screens/app_settings_screen.dart';
import '../screens/home_screen.dart';
import 'browser_controller.dart';
import 'browser_menu.dart';
import 'browser_tab.dart';
import 'download_prompt.dart';
import 'media_ui.dart';
import 'sheets.dart';
import 'tab_view.dart';
import '../download_manager.dart';
import '../l10n.dart';

/// The SDM browser: toolbar, tabs drawer, WebViews, menu and find bar.
class BrowserScreen extends StatefulWidget {
  const BrowserScreen({super.key});

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  final browser = BrowserController.instance;
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  final _urlCtrl = TextEditingController();
  final _urlFocus = FocusNode();
  bool _editing = false;

  final _findCtrl = TextEditingController();
  final _findFocus = FocusNode();
  bool _findVisible = false;

  bool _promptOpen = false;

  // address-bar suggestions (history, bookmarks and Google's suggestions)
  List<_Sugg> _sugg = [];
  Timer? _suggTimer;
  int _suggSeq = 0;
  final Dio _suggDio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 4),
    receiveTimeout: const Duration(seconds: 4),
    responseType: ResponseType.plain,
    headers: {'User-Agent': 'SDM-app'},
  ));

  @override
  void initState() {
    super.initState();
    browser.visible.addListener(_onVisible);
    _onVisible();
    _urlFocus.addListener(() {
      if (!_urlFocus.hasFocus && _editing && mounted) {
        setState(() => _editing = false);
      }
    });
  }

  /// The browser lives inside the main window: it keeps running while another
  /// tab is shown, so "open" follows what is on screen.
  void _onVisible() {
    final v = browser.visible.value;
    browser.screenOpen = v;
    DownloadManager.instance.setBrowserOpen(v);
    if (!v) FocusManager.instance.primaryFocus?.unfocus();
    // a page in a hidden browser must not keep playing sound
    for (final t in browser.tabs) {
      final c = t.controller;
      if (c == null) continue;
      try {
        if (v) {
          c.resume();
        } else {
          c.evaluateJavascript(source: BrowserController.pauseMediaJs);
          c.pause();
        }
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    browser.visible.removeListener(_onVisible);
    browser.screenOpen = false;
    DownloadManager.instance.setBrowserOpen(false);
    browser.detachAll(); // WebViews die with this screen
    _suggTimer?.cancel();
    _warmT?.cancel();
    _urlCtrl.dispose();
    _urlFocus.dispose();
    _findCtrl.dispose();
    _findFocus.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ actions

  Future<void> _handleDownload(DownloadRequest r) async {
    if (_promptOpen || !mounted) return;
    _promptOpen = true;
    try {
      await showDownloadPrompt(context, r);
    } finally {
      _promptOpen = false;
    }
  }

  void _openDownloads() {
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => const HomeScreen(embedded: true)));
  }

  void _startEditing() {
    final t = browser.current;
    setState(() {
      _editing = true;
      _urlCtrl.text = t.showHome ? '' : t.url;
      _urlCtrl.selection =
          TextSelection(baseOffset: 0, extentOffset: _urlCtrl.text.length);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _urlFocus.requestFocus();
    });
    _onUrlChanged('');
  }

  /// Local matches at once, Google's suggestions a moment later.
  Timer? _warmT;

  void _onUrlChanged(String v) {
    final q = v.trim();
    // an address being typed: look it up already, while the person types
    _warmT?.cancel();
    if (q.contains('.') && !q.contains(' ') && q.length > 4) {
      _warmT = Timer(const Duration(milliseconds: 300), () {
        browser.warmHost(q);
      });
    }
    final lower = q.toLowerCase();
    final local = <_Sugg>[];
    final seen = <String>{};
    void add(_Sugg x) {
      if (local.length < 5 && seen.add(x.text)) local.add(x);
    }

    if (q.isEmpty) {
      for (final h in browser.history) {
        add(_Sugg(h.url, _SuggKind.history, h.title));
      }
    } else {
      for (final b in browser.bookmarks) {
        if (b.name.toLowerCase().contains(lower) ||
            b.url.toLowerCase().contains(lower)) {
          add(_Sugg(b.url, _SuggKind.bookmark, b.name));
        }
      }
      for (final h in browser.history) {
        if (h.title.toLowerCase().contains(lower) ||
            h.url.toLowerCase().contains(lower)) {
          add(_Sugg(h.url, _SuggKind.history, h.title));
        }
      }
    }
    setState(() => _sugg = local);
    _suggTimer?.cancel();
    _warmT?.cancel();
    if (q.isEmpty || q.length > 80) return;
    final seq = ++_suggSeq;
    _suggTimer = Timer(const Duration(milliseconds: 250), () async {
      try {
        final r = await _suggDio.get<String>(
            'https://suggestqueries.google.com/complete/search?client=firefox&q=${Uri.encodeQueryComponent(q)}');
        final data = jsonDecode(r.data ?? '[]');
        if (!mounted || seq != _suggSeq || !_editing) return;
        final words = (data is List && data.length > 1 && data[1] is List)
            ? [for (final w in data[1] as List) w.toString()]
            : <String>[];
        setState(() {
          _sugg = [
            ...local,
            for (final w in words.take(6)) _Sugg(w, _SuggKind.search, ''),
          ];
        });
      } catch (_) {
        // offline or blocked: the local matches stay
      }
    });
  }

  void _submitUrl(String v) {
    _suggTimer?.cancel();
    _warmT?.cancel();
    _suggSeq++;
    setState(() => _editing = false);
    _urlFocus.unfocus();
    browser.navigate(v);
  }

  void _openFind() {
    setState(() => _findVisible = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _findFocus.requestFocus();
    });
  }

  void _closeFind() {
    browser.current.findController?.clearMatches();
    setState(() {
      _findVisible = false;
      _findCtrl.clear();
    });
  }

  Future<void> _onBack() async {
    if (_findVisible) {
      _closeFind();
      return;
    }
    if (_editing) {
      _urlFocus.unfocus();
      setState(() => _editing = false);
      return;
    }
    final t = browser.current;
    if (t.showHome && t.controller != null) {
      t.setShowHome(false); // back to the page hidden behind the homepage
      return;
    }
    if (!t.showHome) {
      if (await (t.controller?.canGoBack() ?? Future.value(false))) {
        await t.controller!.goBack();
        return;
      }
      // restored tab: go to the page visited before the last app start
      if (t.controller != null && t.prefix.isNotEmpty) {
        final u = t.prefix.removeLast();
        t.setUrl(u);
        try {
          await t.controller!.evaluateJavascript(
              source: 'location.replace(${jsonEncode(u)})');
        } catch (_) {
          await t.controller!.loadUrl(urlRequest: URLRequest(url: WebUri(u)));
        }
        return;
      }
      if (browser.tabs.length > 1) {
        browser.closeTab(browser.active);
      } else {
        browser.goHome();
      }
      return;
    }
    if (browser.tabs.length > 1) {
      browser.closeTab(browser.active);
      return;
    }
    if (mounted) browser.closeScreen();
  }

  void _showMenu() {
    showBrowserMenu(
      context,
      browser,
      MenuActions(
        onDownloads: _openDownloads,
        onReturn: browser.closeScreen,
        onFind: () {
          if (browser.current.showHome) return;
          _openFind();
        },
        onResources: () =>
            showResourcesSheet(context, browser.current, _handleDownload),
        onHistory: () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => HistoryScreen(browser: browser))),
        onSettings: () => Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => BrowserSettingsScreen(browser: browser))),
        onClearData: () => confirmClearData(context, browser),
        onAbout: () => showAboutDrom(context),
      ),
    );
  }

  // -------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    // The browser sits in the main window even while another tab is shown:
    // it only takes the back button while it is the one on screen.
    return ValueListenableBuilder<bool>(
      valueListenable: browser.visible,
      builder: (context, shown, _) => PopScope(
        canPop: !shown,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && shown) _onBack();
        },
        // Outer builder follows tab list / active index changes; the inner one
        // follows live changes of the active tab (title, URL, loading ...).
        child: ListenableBuilder(
          listenable: browser,
          builder: (context, _) => ListenableBuilder(
            listenable: browser.current,
            builder: (context, _) => _scaffold(context),
          ),
        ),
      ),
    );
  }

  Widget _scaffold(BuildContext context) {
    final t = browser.current;
    t.activated = true; // its WebView is created now
    final cs = Theme.of(context).colorScheme;
    final showMedia =
        browser.captureMedia && !t.showHome && t.media.isNotEmpty;

    final topBar = AppBar(
        primary: false,
        automaticallyImplyLeading: false,
        toolbarHeight: 60,
        titleSpacing: 0,
        leadingWidth: 56,
        // like Chrome's home button: the SDM logo goes back to SDM
        leading: Center(
          child: IconButton(
            tooltip: tr('Return to SDM'),
            icon: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.asset('assets/icon/logo.png',
                  width: 28, height: 28, filterQuality: FilterQuality.high),
            ),
            onPressed: () {
              FocusScope.of(context).unfocus();
              browser.closeScreen();
            },
          ),
        ),
        title: _urlBar(t, cs),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: _tabCounter(cs),
          ),
          IconButton(
            tooltip: tr('Menu'),
            icon: const Icon(Icons.more_vert_rounded),
            onPressed: _showMenu,
          ),
          const SizedBox(width: 2),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: (t.isLoading && !t.showHome)
              ? (t.progress > 0
                  // glides to the new value instead of jumping
                  ? TweenAnimationBuilder<double>(
                      tween: Tween(end: t.progress / 100),
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOutCubic,
                      builder: (_, v, __) => LinearProgressIndicator(
                        value: v,
                        minHeight: 3,
                        backgroundColor: Colors.transparent,
                      ),
                    )
                  : const LinearProgressIndicator(
                      minHeight: 3, backgroundColor: Colors.transparent))
              : const SizedBox(height: 3),
        ),
      );

    return Scaffold(
      key: _scaffoldKey,
      resizeToAvoidBottomInset: true,
      body: _slidingBar(
        topBar,
        t,
        MediaQuery.removePadding(
          context: context,
          removeTop: true,
          child: Stack(
        children: [
          Column(
            children: [
              Expanded(
                child: IndexedStack(
                  index: browser.active,
                  children: [
                    for (final tab in browser.tabs)
                      TabView(
                        key: ValueKey('tab_${tab.id}'),
                        tab: tab,
                        browser: browser,
                        onDownload: _handleDownload,
                      ),
                  ],
                ),
              ),
              if (_findVisible) _findBar(t, cs),
            ],
          ),
          if (_editing) Positioned.fill(child: _suggestionPanel(cs)),
          if (showMedia && !_editing)
            Positioned.fill(
              // keep clear of the find bar when it is open
              bottom: _findVisible ? 64 : 0,
              child: MediaBubble(
                key: ValueKey('bubble_${t.id}'),
                browser: browser,
                tab: t,
                onDownload: _handleDownload,
              ),
            ),
        ],
      ),
        ),
      ),
    );
  }

  /// The address bar slides away by moving, not by resizing the page: the
  /// WebView is only resized once at the start / end, never while it glides.
  Widget _slidingBar(Widget topBar, BrowserTab t, Widget content) {
    const barH = 63.0;
    final top = MediaQuery.of(context).padding.top;
    final bg = Theme.of(context).appBarTheme.backgroundColor ??
        Theme.of(context).colorScheme.surface;
    return ValueListenableBuilder<bool>(
      valueListenable: browser.barHidden,
      builder: (context, hid, _) {
        final hidden = hid &&
            browser.hideBarOnScroll &&
            !t.showHome &&
            !_editing &&
            !_findVisible &&
            // a page that is still opening always shows its address bar
            !(t.isLoading && !t.everLoaded) &&
            t.error == null;
        return TweenAnimationBuilder<double>(
          tween: Tween<double>(end: hidden ? 0.0 : 1.0),
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          child: content,
          builder: (context, v, child) {
            final docked = v >= 1.0;
            return Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                // the page: full size while moving, below the bar when docked
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  top: top + (docked ? barH : 0),
                  child: Transform.translate(
                    offset: Offset(0, docked ? 0 : v * barH),
                    child: child,
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: top,
                  height: barH,
                  child: Transform.translate(
                    offset: Offset(0, -(1 - v) * barH),
                    child: topBar,
                  ),
                ),
                // the status bar strip stays
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: top,
                  child: ColoredBox(color: bg),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _suggestionPanel(ColorScheme cs) {
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: _sugg.isEmpty
          ? const SizedBox.expand()
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: 4),
              children: [
                for (final x in _sugg)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      switch (x.kind) {
                        _SuggKind.search => Icons.search_rounded,
                        _SuggKind.history => Icons.history_rounded,
                        _SuggKind.bookmark => Icons.star_rounded,
                      },
                      color: x.kind == _SuggKind.bookmark
                          ? const Color(0xFFF59E0B)
                          : cs.onSurfaceVariant,
                    ),
                    title: Text(
                      x.kind == _SuggKind.search || x.title.isEmpty
                          ? x.text
                          : x.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: (x.kind == _SuggKind.search || x.title.isEmpty)
                        ? null
                        : Text(x.text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: cs.outline, fontSize: 12)),
                    trailing: x.kind == _SuggKind.search
                        ? IconButton(
                            tooltip: tr('Use'),
                            icon: const Icon(Icons.north_west_rounded,
                                size: 18),
                            onPressed: () {
                              _urlCtrl.value = TextEditingValue(
                                text: x.text,
                                selection: TextSelection.collapsed(
                                    offset: x.text.length),
                              );
                              _onUrlChanged(x.text);
                            },
                          )
                        : null,
                    onTap: () => _submitUrl(x.text),
                  ),
              ],
            ),
    );
  }

  /// The tab switcher: a picture of this page is taken first, so its card
  /// is up to date.
  Future<void> _openGrid() async {
    FocusScope.of(context).unfocus();
    await browser.captureThumb(browser.current);
    if (!mounted) return;
    await Navigator.push(
      context,
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 200),
        reverseTransitionDuration: const Duration(milliseconds: 160),
        pageBuilder: (_, __, ___) => TabsGridScreen(browser: browser),
        transitionsBuilder: (_, a, __, child) => FadeTransition(
          opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1)
                .animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _tabCounter(ColorScheme cs) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: _openGrid,
      child: Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: cs.onSurface, width: 1.8),
        ),
        child: Text('${browser.tabs.length}',
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
      ),
    );
  }

  Widget _urlBar(BrowserTab t, ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onHome = t.showHome || t.url.isEmpty;

    Widget leading;
    if (onHome) {
      leading = Icon(Icons.search_rounded, size: 20, color: cs.outline);
    } else if (t.isSecure) {
      leading = const Icon(Icons.lock_rounded,
          size: 18, color: Color(0xFF16A34A));
    } else if (t.isHttp) {
      leading = const Icon(Icons.lock_open_rounded,
          size: 18, color: Color(0xFFF59E0B));
    } else {
      leading = Icon(Icons.info_outline_rounded, size: 18, color: cs.outline);
    }

    return Container(
      height: 42,
      padding: const EdgeInsets.only(left: 12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1B222C) : const Color(0xFFE9EDF5),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        children: [
          InkResponse(
            radius: 22,
            onTap: onHome || _editing
                ? null
                : () => showSiteInfo(context, browser, t),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: leading,
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _editing
                ? TextField(
                    controller: _urlCtrl,
                    focusNode: _urlFocus,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.go,
                    onSubmitted: _submitUrl,
                    onChanged: _onUrlChanged,
                    style: const TextStyle(fontSize: 14.5),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: false,
                      hintText: tr('Search or type a URL'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  )
                : GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _startEditing,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        onHome
                            ? 'Search or type a URL'
                            : (t.host.isNotEmpty ? t.host : t.url),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 14.5,
                            color: onHome ? cs.outline : cs.onSurface),
                      ),
                    ),
                  ),
          ),
          if (_editing && _urlCtrl.text.isNotEmpty)
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () => setState(_urlCtrl.clear),
            )
          else
            IconButton(
              tooltip: t.isLoading ? tr('Stop') : tr('Refresh'),
              visualDensity: VisualDensity.compact,
              icon: Icon(
                  t.isLoading ? Icons.close_rounded : Icons.refresh_rounded,
                  size: 20),
              onPressed: onHome ? null : () => browser.reload(),
            ),
        ],
      ),
    );
  }

  Widget _findBar(BrowserTab t, ColorScheme cs) {
    final has = _findCtrl.text.isNotEmpty;
    return Material(
      color: Theme.of(context).cardTheme.color ?? cs.surface,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _findCtrl,
                  focusNode: _findFocus,
                  textInputAction: TextInputAction.search,
                  onChanged: (v) {
                    setState(() {});
                    if (v.isEmpty) {
                      t.findController?.clearMatches();
                    } else {
                      t.findController?.findAll(find: v);
                    }
                  },
                  onSubmitted: (_) => t.findController?.findNext(forward: true),
                  decoration: InputDecoration(
                    hintText: tr('Find in page'),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                has
                    ? (t.findTotal == 0
                        ? '0/0'
                        : '${t.findActive + 1}/${t.findTotal}')
                    : '',
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
              ),
              IconButton(
                tooltip: tr('Previous'),
                icon: const Icon(Icons.keyboard_arrow_up_rounded),
                onPressed: has
                    ? () => t.findController?.findNext(forward: false)
                    : null,
              ),
              IconButton(
                tooltip: tr('Next'),
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
                onPressed: has
                    ? () => t.findController?.findNext(forward: true)
                    : null,
              ),
              IconButton(
                tooltip: tr('Close'),
                icon: const Icon(Icons.close_rounded),
                onPressed: _closeFind,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _SuggKind { search, history, bookmark }

class _Sugg {
  final String text; // what is opened / searched
  final _SuggKind kind;
  final String title; // page title (history, bookmarks)
  const _Sugg(this.text, this.kind, this.title);
}
