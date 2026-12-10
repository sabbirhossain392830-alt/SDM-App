import '../pull_refresh.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'browser_controller.dart';
import 'browser_tab.dart';
import '../l10n.dart';

/// Left-side navigation panel listing every open tab, live.
class TabsDrawer extends StatefulWidget {
  final BrowserController browser;
  final VoidCallback onClose;
  const TabsDrawer({super.key, required this.browser, required this.onClose});

  @override
  State<TabsDrawer> createState() => _TabsDrawerState();
}

class _TabsDrawerState extends State<TabsDrawer> {
  bool _searching = false;
  late final ScrollController _sc = ScrollController(
      initialScrollOffset:
          ((widget.browser.active - 2) * 78.0).clamp(0.0, 100000.0));
  String _query = '';

  BrowserController get b => widget.browser;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Drawer(
      width: 330,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(right: Radius.circular(24)),
      ),
      child: SafeArea(
        child: ListenableBuilder(
          listenable: b,
          builder: (context, _) {
            final q = _query.trim().toLowerCase();
            final indices = <int>[
              for (var i = 0; i < b.tabs.length; i++)
                if (q.isEmpty ||
                    b.tabs[i].displayTitle.toLowerCase().contains(q) ||
                    b.tabs[i].url.toLowerCase().contains(q))
                  i,
            ];
            return Column(
              children: [
                _header(cs),
                const Divider(height: 1),
                Expanded(
                  child: indices.isEmpty
                      ? Center(
                          child: T('No matching tabs',
                              style: TextStyle(color: cs.outline)))
                      : PullRefresh(
                          child: ReorderableListView.builder(
                          scrollController: _sc,
                          physics: kPullPhysics,
                          buildDefaultDragHandles: false,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 8),
                          itemCount: indices.length,
                          onReorder: (o, n) {
                            // dragging is only on while the list is not filtered
                            if (q.isNotEmpty) return;
                            if (n > o) n--;
                            b.moveTab(o, n);
                          },
                          itemBuilder: (_, k) {
                            final i = indices[k];
                            final tab = b.tabs[i];
                            return Dismissible(
                              key: ValueKey(tab.id),
                              background: _swipeBg(cs, Alignment.centerLeft),
                              secondaryBackground:
                                  _swipeBg(cs, Alignment.centerRight),
                              onDismissed: (_) =>
                                  b.closeTab(b.tabs.indexOf(tab)),
                              child: _TabTile(
                                tab: tab,
                                number: i + 1,
                                dragIndex: q.isEmpty ? k : null,
                                active: i == b.active,
                                onTap: () {
                                  b.switchTo(i);
                                  widget.onClose();
                                },
                                onClose: () => b.closeTab(i),
                                onLongPress: () => _tabMenu(tab),
                              ),
                            );
                          },
                        )),
                ),
                const Divider(height: 1),
                _bottomBar(cs),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _swipeBg(ColorScheme cs, Alignment al) => Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        alignment: al,
        decoration: BoxDecoration(
          color: cs.errorContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(Icons.close_rounded, color: cs.onErrorContainer),
      );

  Future<void> _confirmCloseAll() async {
    if (b.tabs.length <= 1) {
      b.closeAllTabs();
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${tr('Close all tabs')} (${b.tabs.length})?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const T('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const T('Close all tabs')),
        ],
      ),
    );
    if (ok == true) b.closeAllTabs();
  }

  /// Long-press on a tab: the usual things to do with it.
  Future<void> _tabMenu(BrowserTab tab) async {
    final hasUrl = tab.url.startsWith('http');
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(tab.displayTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          ),
          if (hasUrl)
            ListTile(
              leading: const Icon(Icons.copy_all_outlined),
              title: const T('Duplicate tab'),
              onTap: () => Navigator.pop(ctx, 'dup'),
            ),
          if (hasUrl)
            ListTile(
              leading: const Icon(Icons.link_rounded),
              title: const T('Copy Link'),
              onTap: () => Navigator.pop(ctx, 'copy'),
            ),
          if (hasUrl)
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: const T('Share'),
              onTap: () => Navigator.pop(ctx, 'share'),
            ),
          if (b.tabs.indexOf(tab) > 0)
            ListTile(
              leading: const Icon(Icons.vertical_align_top_rounded),
              title: const T('Move to top'),
              onTap: () => Navigator.pop(ctx, 'top'),
            ),
          if (b.tabs.length > 1)
            ListTile(
              leading: const Icon(Icons.layers_clear_outlined),
              title: const T('Close other tabs'),
              onTap: () => Navigator.pop(ctx, 'others'),
            ),
          ListTile(
            leading: Icon(Icons.close_rounded,
                color: Theme.of(ctx).colorScheme.error),
            title: const T('Close tab'),
            onTap: () => Navigator.pop(ctx, 'close'),
          ),
        ]),
      ),
    );
    if (!mounted || choice == null) return;
    final i = b.tabs.indexOf(tab);
    switch (choice) {
      case 'dup':
        b.newTab(url: tab.url, activate: false, incognito: tab.incognito);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: tab.url));
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
              content: Text(tr('Link copied'))));
        }
      case 'share':
        Share.share(tab.url);
      case 'top':
        b.moveTab(i, 0);
      case 'others':
        b.switchTo(i);
        b.closeOtherTabs();
      case 'close':
        b.closeTab(i);
    }
  }

  Widget _header(ColorScheme cs) {
    if (_searching) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
        child: Row(children: [
          Expanded(
            child: TextField(
              autofocus: true,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: tr('Search tabs'),
                isDense: true,
                prefixIcon: Icon(Icons.search_rounded, size: 20),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close_rounded),
            onPressed: () => setState(() {
              _searching = false;
              _query = '';
            }),
          ),
        ]),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
      child: Row(children: [
        Icon(Icons.view_list_rounded, color: cs.primary),
        const SizedBox(width: 12),
        Expanded(
          child: Row(children: [
            const T('Tabs',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: cs.primaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('${b.tabs.length}',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: cs.onPrimaryContainer)),
            ),
          ]),
        ),
        IconButton(
          tooltip: tr('Previous tab'),
          icon: const Icon(Icons.undo_rounded),
          onPressed: b.hasPreviousTab
              ? () {
                  b.previousTab();
                  widget.onClose();
                }
              : null,
        ),
        IconButton(
          tooltip: tr('New Incognito Tab'),
          icon: const Icon(Icons.visibility_off_outlined),
          onPressed: () {
            b.newTab(incognito: true);
            widget.onClose();
          },
        ),
        IconButton(
          tooltip: tr('Search tabs'),
          icon: const Icon(Icons.search_rounded),
          onPressed: () => setState(() => _searching = true),
        ),
        PopupMenuButton<String>(
          onSelected: (v) {
            switch (v) {
              case 'others':
                b.closeOtherTabs();
              case 'all':
                _confirmCloseAll();
              case 'reopen':
                b.reopenClosedTab();
                widget.onClose();
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(
                value: 'reopen',
                enabled: b.closedUrls.isNotEmpty,
                child: Text(tr('Reopen closed tab'))),
            PopupMenuItem(
                value: 'others',
                enabled: b.tabs.length > 1,
                child: Text(tr('Close other tabs'))),
            PopupMenuItem(value: 'all', child: Text(tr('Close all tabs'))),
          ],
        ),
      ]),
    );
  }

  Widget _bottomBar(ColorScheme cs) {
    // Re-evaluate Back/Forward state whenever the active tab changes.
    return ListenableBuilder(
      listenable: b.current,
      builder: (context, _) {
        final t = b.current;
        final canBack = t.canGoBack || (t.showHome && t.controller != null);
        final canFwd = t.canGoForward && !t.showHome;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _action(Icons.arrow_back_rounded, 'Back',
                  canBack ? () => b.goBack() : null),
              _action(Icons.home_rounded, 'Home', () {
                b.goHome();
                widget.onClose();
              }),
              _action(Icons.arrow_forward_rounded, 'Forward',
                  canFwd ? () => b.goForward() : null),
              _action(Icons.add_rounded, 'New tab', () {
                b.newTab();
                widget.onClose();
              }, filled: true),
            ],
          ),
        );
      },
    );
  }

  Widget _action(IconData icon, String tip, VoidCallback? onTap,
      {bool filled = false}) {
    return filled
        ? IconButton.filled(tooltip: tr(tip), icon: Icon(icon), onPressed: onTap)
        : IconButton(tooltip: tr(tip), icon: Icon(icon), onPressed: onTap);
  }
}

class _TabTile extends StatelessWidget {
  final BrowserTab tab;
  final int number;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final VoidCallback onLongPress;
  final int? dragIndex; // null: no dragging (list is filtered)

  const _TabTile({
    super.key,
    required this.tab,
    required this.number,
    required this.active,
    required this.onTap,
    required this.onClose,
    required this.onLongPress,
    this.dragIndex,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // Each tile follows its own tab, so title / URL / favicon / loading state
    // are always current.
    return ListenableBuilder(
      listenable: tab,
      builder: (context, _) {
        final loading = tab.isLoading;
        final subtitle = tab.url.isEmpty
            ? tr('Homepage')
            : (tab.host.isNotEmpty ? tab.host : tab.url);
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 3),
          decoration: BoxDecoration(
            color: active ? cs.primaryContainer.withValues(alpha: 0.55) : null,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: active ? cs.primary : Colors.transparent,
              width: 1.4,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Stack(
              children: [
                InkWell(
                  onTap: onTap,
                  onLongPress: onLongPress,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 10, 2, 10),
                    child: Row(
                      children: [
                        _numberHandle(cs),
                        _favicon(cs),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(tab.displayTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14)),
                              const SizedBox(height: 2),
                              Text(
                                loading
                                    ? '${tr('Loading…')} ${tab.progress}%'
                                    : subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12,
                                    color: loading
                                        ? cs.primary
                                        : cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: tr('Close tab'),
                          icon: const Icon(Icons.close_rounded, size: 20),
                          onPressed: onClose,
                        ),
                      ],
                    ),
                  ),
                ),
                if (loading)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: tab.progress / 100,
                      minHeight: 3,
                      backgroundColor: Colors.transparent,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The tab number; pressing and dragging it moves the tab up or down.
  Widget _numberHandle(ColorScheme cs) {
    final n = SizedBox(
      width: 26,
      height: 40,
      child: Center(
        child: Text('$number',
            style: TextStyle(
                fontWeight: FontWeight.w700,
                color: active ? cs.primary : cs.outline)),
      ),
    );
    return dragIndex == null
        ? n
        : ReorderableDragStartListener(index: dragIndex!, child: n);
  }

  Widget _favicon(ColorScheme cs) {
    final fav = tab.favicon;
    return Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: tab.incognito
          ? Icon(Icons.visibility_off_rounded, size: 18, color: cs.primary)
          : fav != null && fav.isNotEmpty
          ? ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.memory(fav,
                  width: 20,
                  height: 20,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => _letter(cs)),
            )
          : _letter(cs),
    );
  }

  Widget _letter(ColorScheme cs) {
    final src = tab.host.isNotEmpty ? tab.host : '';
    if (src.isEmpty) {
      return Icon(Icons.public_rounded, size: 18, color: cs.outline);
    }
    return Text(src[0].toUpperCase(),
        style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary));
  }
}
