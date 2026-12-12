import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../l10n.dart';
import 'browser_controller.dart';
import 'browser_tab.dart';

/// Every open tab as a card with a picture of its page, like Chrome.
class TabsGridScreen extends StatefulWidget {
  final BrowserController browser;
  const TabsGridScreen({super.key, required this.browser});

  @override
  State<TabsGridScreen> createState() => _TabsGridScreenState();
}

class _TabsGridScreenState extends State<TabsGridScreen> {
  late bool _incog = widget.browser.current.incognito;
  final _qc = TextEditingController();
  String _q = '';

  BrowserController get b => widget.browser;

  @override
  void dispose() {
    _qc.dispose();
    super.dispose();
  }

  void _newTab() {
    b.newTab(incognito: _incog);
    Navigator.pop(context);
  }

  Future<void> _closeAll() async {
    final mine = [for (final t in b.tabs) if (t.incognito == _incog) t];
    if (mine.isEmpty) return;
    if (mine.length > 1) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${tr('Close all tabs')} (${mine.length})?'),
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
      if (ok != true) return;
    }
    for (final t in mine) {
      b.closeTab(b.tabs.indexOf(t));
    }
  }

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
      case 'others':
        b.switchTo(b.tabs.indexOf(tab));
        b.closeOtherTabs();
      case 'close':
        b.closeTab(b.tabs.indexOf(tab));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: b,
          builder: (context, _) {
            final nNormal = b.tabs.where((t) => !t.incognito).length;
            final nInc = b.tabs.where((t) => t.incognito).length;
            final q = _q.trim().toLowerCase();
            final shown = [
              for (final t in b.tabs)
                if (t.incognito == _incog &&
                    (q.isEmpty ||
                        t.displayTitle.toLowerCase().contains(q) ||
                        t.url.toLowerCase().contains(q)))
                  t
            ];
            return Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
                child: Row(children: [
                  IconButton.filledTonal(
                    tooltip: tr('New Tab'),
                    icon: const Icon(Icons.add_rounded),
                    onPressed: _newTab,
                  ),
                  Expanded(
                    child: Center(
                      child: _segments(cs, nNormal, nInc),
                    ),
                  ),
                  PopupMenuButton<String>(
                    onSelected: (v) {
                      if (v == 'all') _closeAll();
                      if (v == 'reopen') b.reopenClosedTab();
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                          value: 'all', child: Text(tr('Close all tabs'))),
                      if (b.closedUrls.isNotEmpty)
                        PopupMenuItem(
                            value: 'reopen',
                            child: Text(tr('Reopen Closed Tab'))),
                    ],
                  ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: TextField(
                  controller: _qc,
                  onChanged: (v) => setState(() => _q = v),
                  decoration: InputDecoration(
                    hintText: tr('Search your tabs'),
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _q.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => setState(() {
                              _q = '';
                              _qc.clear();
                            }),
                          ),
                    filled: true,
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(28),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: shown.isEmpty
                    ? Center(
                        child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                  _incog
                                      ? Icons.visibility_off_outlined
                                      : Icons.tab_outlined,
                                  size: 48,
                                  color: cs.outline),
                              const SizedBox(height: 10),
                              T(_incog ? 'No incognito tabs' : 'No matching tabs',
                                  style: TextStyle(color: cs.outline)),
                              const SizedBox(height: 14),
                              FilledButton.tonal(
                                  onPressed: _newTab,
                                  child: const T('New Tab')),
                            ]),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(14, 4, 14, 20),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.78,
                        ),
                        itemCount: shown.length,
                        itemBuilder: (_, k) => _card(cs, shown[k]),
                      ),
              ),
            ]);
          },
        ),
      ),
    );
  }

  Widget _segments(ColorScheme cs, int nNormal, int nInc) {
    Widget seg(bool incog, Widget icon, int n) {
      final on = _incog == incog;
      return InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () => setState(() => _incog = incog),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 64,
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? cs.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(24),
          ),
          child: icon,
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(28),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        seg(
            false,
            Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: cs.onSurface, width: 1.8),
              ),
              child: Text('$nNormal',
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, fontSize: 12)),
            ),
            nNormal),
        seg(
            true,
            Stack(clipBehavior: Clip.none, children: [
              const Icon(Icons.visibility_off_outlined, size: 24),
              if (nInc > 0)
                Positioned(
                  right: -8,
                  top: -6,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
                    decoration: BoxDecoration(
                        color: cs.primary,
                        borderRadius: BorderRadius.circular(8)),
                    child: Text('$nInc',
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: cs.onPrimary)),
                  ),
                ),
            ]),
            nInc),
      ]),
    );
  }

  Widget _card(ColorScheme cs, BrowserTab tab) {
    final active = identical(tab, b.current);
    final home = tab.showHome || tab.url.isEmpty;
    Widget fav;
    if (tab.favicon != null) {
      fav = ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Image.memory(tab.favicon!, width: 18, height: 18));
    } else {
      fav = Container(
        width: 18,
        height: 18,
        alignment: Alignment.center,
        decoration: BoxDecoration(
            color: cs.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(5)),
        child: Text(
            tab.host.isNotEmpty ? tab.host[0].toUpperCase() : 'N',
            style: TextStyle(
                fontSize: 11, fontWeight: FontWeight.w800, color: cs.primary)),
      );
    }

    Widget picture;
    if (tab.thumb != null && !tab.incognito && !home) {
      picture = Image.memory(tab.thumb!,
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          gaplessPlayback: true,
          width: double.infinity,
          height: double.infinity);
    } else {
      picture = Container(
        color: cs.surfaceContainerHighest,
        alignment: Alignment.center,
        child: Icon(
            tab.incognito
                ? Icons.visibility_off_outlined
                : (home ? Icons.search_rounded : Icons.public_rounded),
            size: 40,
            color: cs.outline),
      );
    }

    return Dismissible(
      key: ValueKey(tab.id),
      onDismissed: (_) => b.closeTab(b.tabs.indexOf(tab)),
      child: Material(
        color: active ? cs.primaryContainer : cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            final i = b.tabs.indexOf(tab);
            if (i >= 0) b.switchTo(i);
            Navigator.pop(context);
          },
          onLongPress: () => _tabMenu(tab),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 2, 4),
              child: Row(children: [
                fav,
                const SizedBox(width: 8),
                Expanded(
                  child: Text(tr(tab.displayTitle),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: active
                              ? cs.onPrimaryContainer
                              : cs.onSurface)),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.close_rounded,
                      size: 20,
                      color: active
                          ? cs.onPrimaryContainer
                          : cs.onSurfaceVariant),
                  onPressed: () => b.closeTab(b.tabs.indexOf(tab)),
                ),
              ]),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                child: ClipRRect(
                    borderRadius: BorderRadius.circular(16), child: picture),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
