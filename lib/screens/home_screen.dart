
import '../audio_extract.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'dart:io';

import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_share.dart';
import '../browser/download_prompt.dart';
import '../download_manager.dart';
import '../models.dart';
import '../open_file.dart';
import '../theme.dart';
import '../update_ui.dart';
import '../updater.dart';
import '../browser/browser_controller.dart';
import '../facebook_source.dart';
import '../youtube_source.dart';
import 'app_settings_screen.dart';
import 'home_hero.dart';
import '../flow_widgets.dart';
import '../l10n.dart';
import '../media_thumb.dart';
import '../player/player_screen.dart' show cleanFileName;

enum _Filter { all, active, completed }

/// A folder of finished downloads shown in the Play tab.
class _Folder {
  final String path;
  final List<DownloadItem> items;
  _Folder(this.path, this.items);
  String get name {
    final parts = path.split('/').where((e) => e.isNotEmpty).toList();
    return parts.isEmpty ? path : parts.last;
  }
}

class HomeScreen extends StatefulWidget {
  /// true when opened from the browser's "Downloads" menu entry.
  final bool embedded;

  /// true when it is the Download tab of the main screen.
  final bool tab;

  /// true when it is the Play tab: speed card, filters and the downloads list.
  final bool library;

  /// true while the Play tab has a folder open or files selected: the system
  /// back button then closes that first, before the main screen changes tab.
  static final ValueNotifier<bool> libraryBusy = ValueNotifier<bool>(false);
  const HomeScreen(
      {super.key,
      this.embedded = false,
      this.tab = false,
      this.library = false});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final dm = DownloadManager.instance;
  _Filter _filter = _Filter.all;
  final Set<String> _sel = {};

  /// Play tab: the folder that is open (null = the list of folders).
  String? _folder;

  /// ids of finished downloads that were already opened (no "new" badge).
  Set<String> _seen = {};
  bool _seenLoaded = false;

  Future<void> _loadSeen() async {
    try {
      final p = await SharedPreferences.getInstance();
      final l = p.getStringList('play_seen');
      if (l != null) {
        _seen = l.toSet();
      } else {
        // first start with folders: everything that exists now counts as seen
        _seen = dm.items
            .where((e) => e.status == DlStatus.completed)
            .map((e) => e.id)
            .toSet();
        await p.setStringList('play_seen', _seen.toList());
      }
    } catch (_) {}
    _seenLoaded = true;
    if (mounted) setState(() {});
  }

  Future<void> _markSeen(String id) async {
    if (_seen.add(id)) {
      if (mounted) setState(() {});
      try {
        final p = await SharedPreferences.getInstance();
        await p.setStringList('play_seen', _seen.toList());
      } catch (_) {}
    }
  }

  bool get _selecting => _sel.isNotEmpty;

  @override
  void initState() {
    super.initState();
    dm.addListener(_rebuild);
    dm.lowBattery.addListener(_onLowBattery);
    UpdateChecker.instance.addListener(_rebuild);
    if (widget.library) _loadSeen();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.embedded) {
        maybeShowWhatsNew(context);
        maybePromptUpdate(context);
      }
    });
  }

  void _onLowBattery() {
    final n = dm.lowBattery.value;
    if (n == null || !mounted) return;
    dm.lowBattery.value = null;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 8),
        content: Text(
            '${tr('Battery is low')} ($n%). ${tr('A big download may stop if the phone switches off.')}'),
      ));
  }

  @override
  void dispose() {
    dm.removeListener(_rebuild);
    dm.lowBattery.removeListener(_onLowBattery);
    UpdateChecker.instance.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (!mounted) return;
    setState(() {});
    if (!widget.embedded && UpdateChecker.instance.hasUpdate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
          maybePromptUpdate(context);
        }
      });
    }
  }

  Future<void> _refresh() async {
    await dm.refresh();
    await _checkAccess();
    await UpdateChecker.instance.check(silent: true);
  }

  // ------------------------------------------------------------ actions

  Future<void> _showAddSheet() async {
    final ctrl = TextEditingController();
    // starts empty: the person pastes the link themselves (paste button)
    if (!mounted) return;

    final url = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      sheetAnimationStyle: const AnimationStyle(
        duration: Duration(milliseconds: 420),
        reverseDuration: Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      ),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 4, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const T('New download',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            T('Paste a direct link to a file',
                style: TextStyle(
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            FutureBuilder<ClipboardData?>(
              future: Clipboard.getData('text/plain'),
              builder: (c, snap) {
                final t = snap.data?.text?.trim() ?? '';
                if (!(t.startsWith('http://') || t.startsWith('https://'))) {
                  return const SizedBox.shrink();
                }
                final cs = Theme.of(c).colorScheme;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Material(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(14),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => Navigator.pop(ctx, t),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(children: [
                          Icon(Icons.content_paste_go_rounded,
                              color: cs.onPrimaryContainer),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                T('Copied link found',
                                    style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: cs.onPrimaryContainer)),
                                Text(t,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: cs.onPrimaryContainer)),
                              ],
                            ),
                          ),
                          Icon(Icons.download_rounded,
                              color: cs.onPrimaryContainer),
                        ]),
                      ),
                    ),
                  ),
                );
              },
            ),
            TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: TextInputType.url,
              minLines: 1,
              maxLines: 3,
              decoration: InputDecoration(
                hintText: tr('https://example.com/file.zip'),
                prefixIcon: const Icon(Icons.link_rounded),
                suffixIcon: IconButton(
                  tooltip: tr('Paste'),
                  icon: const Icon(Icons.content_paste_rounded),
                  onPressed: () async {
                    final c = await Clipboard.getData('text/plain');
                    if (c?.text != null) ctrl.text = c!.text!.trim();
                  },
                ),
              ),
              onSubmitted: (v) => Navigator.pop(ctx, v),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, ctrl.text),
                icon: const Icon(Icons.download_rounded),
                label: const T('Start download'),
              ),
            ),
          ],
        ),
      ),
    );
    if (url == null || url.trim().isEmpty) return;
    await _add(url);
  }

  /// A pasted link goes through the same download popup as the browser:
  /// details, file name and save folder are shown before anything starts.
  Future<void> _add(String url) async {
    final u = url.trim();
    final uri = Uri.tryParse(u);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(tr('Enter a valid http/https link')),
        ),
      );
      return;
    }
    if (!mounted) return;
    // YouTube / Facebook video links get the quality list
    if (isYoutubeLink(u)) {
      await showYoutubeSheet(context, u);
      return;
    }
    if (isFacebookVideoLink(u)) {
      await showFacebookSheet(context, u);
      return;
    }
    await showDownloadPrompt(context, DownloadRequest(url: u));
  }

  // ------------------------------------------------------- selection

  void _toggle(DownloadItem d) {
    setState(() {
      if (!_sel.remove(d.id)) _sel.add(d.id);
    });
  }

  void _selectAll() {
    setState(() {
      final ids = _visible.map((e) => e.id).toSet();
      if (_sel.containsAll(ids)) {
        _sel.clear();
      } else {
        _sel.addAll(ids);
      }
    });
  }

  Future<void> _deleteSelected() async {
    final chosen = dm.items.where((e) => _sel.contains(e.id)).toList();
    if (chosen.isEmpty) return;
    var withFiles = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(L10n.instance.isBn
              ? '${chosen.length} টি ডাউনলোড মুছবেন?'
              : 'Delete ${chosen.length} download${chosen.length == 1 ? '' : 's'}?'),
          content: CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: withFiles,
            onChanged: (v) => setD(() => withFiles = v ?? false),
            title: const T('Also delete the files from the phone'),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const T('Cancel')),
            FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(ctx).colorScheme.error),
                onPressed: () => Navigator.pop(ctx, true),
                child: const T('Delete')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    setState(_sel.clear);
    await dm.removeMany(chosen, deleteFiles: withFiles);
  }

  Future<void> _openBrowser() async {
    BrowserController.instance.openScreen();
  }

  Future<void> _confirmRemove(DownloadItem d) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (d.status == DlStatus.completed)
              ListTile(
                leading: const Icon(Icons.open_in_new_rounded),
                title: const T('Open in another app'),
                onTap: () => Navigator.pop(ctx, 'external'),
              ),
            if (d.status == DlStatus.completed && isVideoFile(d.savePath))
              ListTile(
                leading: const Icon(Icons.music_note_rounded),
                title: const T('Extract audio'),
                subtitle: const T('Save the sound as a separate music file'),
                onTap: () => Navigator.pop(ctx, 'audio'),
              ),
            ListTile(
              leading: const Icon(Icons.refresh_rounded),
              title: const T('Redownload'),
              onTap: () => Navigator.pop(ctx, 'redo'),
            ),
            if (d.status == DlStatus.completed)
              ListTile(
                leading: const Icon(Icons.share_rounded),
                title: const T('Share'),
                onTap: () => Navigator.pop(ctx, 'share'),
              ),
            if (d.url.startsWith('http'))
              ListTile(
                leading: const Icon(Icons.link_rounded),
                title: const T('Copy link'),
                onTap: () => Navigator.pop(ctx, 'copy'),
              ),
            ListTile(
              leading: const Icon(Icons.playlist_remove_rounded),
              title: const T('Remove from list'),
              onTap: () => Navigator.pop(ctx, 'remove'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded,
                  color: Theme.of(ctx).colorScheme.error),
              title: T('Delete file too',
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (choice == 'copy') {
      await _copyLink(d);
    } else if (choice == 'share') {
      await _shareFile(d);
    } else if (choice == 'external') {
      await openExternal(d.savePath);
    } else if (choice == 'audio') {
      await extractAudio(d.savePath);
    } else if (choice == 'redo') {
      await _redownload(d);
    } else if (choice == 'remove') {
      await dm.remove(d);
    } else if (choice == 'delete') {
      await dm.remove(d, deleteFile: true);
    }
  }

  /// Copies the link; if the phone refuses the clipboard, the link is shown
  /// so it can still be copied by hand.
  Future<void> _copyLink(DownloadItem d) async {
    final link = d.url.trim();
    var ok = true;
    try {
      await Clipboard.setData(ClipboardData(text: link));
      // read it back: some phones silently ignore the write
      final back = await Clipboard.getData('text/plain');
      if (back?.text != null && back!.text != link) ok = false;
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (ok) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          behavior: SnackBarBehavior.floating, content: T('Link copied')));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const T('Link'),
        content: SelectableText(link),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const T('Close')),
          FilledButton(
              onPressed: () {
                Share.share(link);
                Navigator.pop(ctx);
              },
              child: const T('Share')),
        ],
      ),
    );
  }

  /// Sends the finished file itself to another app (WhatsApp, Bluetooth...).
  Future<void> _shareFile(DownloadItem d) async {
    final f = File(d.savePath);
    if (!await f.exists()) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: T('File not found. It may have been moved or deleted.')));
      return;
    }
    try {
      await Share.shareXFiles([XFile(d.savePath, name: d.fileName)],
          subject: cleanFileName(d.fileName));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: T('Could not share this file')));
    }
  }

  /// Opens a finished file; says so when it was deleted or moved.
  Future<void> _openFile(DownloadItem d) {
    _markSeen(d.id);
    return openDownloaded(d.savePath);
  }

  Future<void> _redownload(DownloadItem d) async {
    if (d.downloaded > 0 || d.status == DlStatus.completed) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const T('Redownload this file?'),
          content: const T(
              'The partial or finished file will be deleted and downloaded again.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const T('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const T('Redownload')),
          ],
        ),
      );
      if (ok != true) return;
    }
    await dm.redownload(d);
  }

  // ------------------------------------------------------------ app menu

  Widget _appMenu() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    PopupMenuItem<String> entry(String value, IconData icon, String label,
        {IconData? trailing, String? note}) {
      return PopupMenuItem<String>(
        value: value,
        child: Row(
          children: [
            Icon(icon, size: 22),
            const SizedBox(width: 14),
            Expanded(child: Text(tr(label))),
            if (note != null)
              Text(note,
                  style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.outline)),
            if (trailing != null) Icon(trailing, size: 22),
          ],
        ),
      );
    }

    final hasUpdate = UpdateChecker.instance.hasUpdate;
    return PopupMenuButton<String>(
      tooltip: tr('More'),
      // a small dot shows when a new version is available
      icon: Badge(
        isLabelVisible: hasUpdate,
        smallSize: 9,
        child: const Icon(Icons.more_vert_rounded),
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      onSelected: _onMenu,
      itemBuilder: (_) => [
        entry('wifi', Icons.wifi_rounded, 'Wi-Fi only',
            trailing: dm.wifiOnly
                ? Icons.check_box_rounded
                : Icons.check_box_outline_blank_rounded),
        entry('theme', dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            dark ? 'Light mode' : 'Night mode'),
        entry('lang', Icons.language_rounded, 'Language',
            note: L10n.instance.isBn ? 'বাংলা' : 'English'),
        const PopupMenuDivider(),
        entry('share', Icons.share_rounded, 'Share app'),
        entry('settings', Icons.settings_outlined, 'Settings'),
        entry('about', Icons.info_outline_rounded, 'About',
            note: hasUpdate ? tr('New update') : null),
        entry('exit', Icons.exit_to_app_rounded, 'Exit'),
      ],
    );
  }

  Future<void> _onMenu(String v) async {
    switch (v) {
      case 'wifi':
        await dm.setWifiOnly(!dm.wifiOnly);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          content:
              Text(tr(dm.wifiOnly ? 'Wi-Fi only is on' : 'Wi-Fi only is off')),
        ));
        break;
      case 'theme':
        final dark = Theme.of(context).brightness == Brightness.dark;
        await BrowserController.instance
            .setThemeMode(dark ? ThemeMode.light : ThemeMode.dark);
        break;
      case 'lang':
        await showLanguageDialog(context);
        break;
      case 'share':
        await shareApp();
        break;
      case 'settings':
        await Navigator.push<void>(
          context,
          MaterialPageRoute(builder: (_) => const AppSettingsScreen()),
        );
        break;
      case 'about':
        showAboutDrom(context);
        break;
      case 'exit':
        await SystemNavigator.pop();
        break;
    }
  }

  // -------------------------------------------------------------- build

  List<DownloadItem> get _visible {
    switch (_filter) {
      case _Filter.active:
        return dm.items
            .where((e) => e.status != DlStatus.completed)
            .toList();
      case _Filter.completed:
        return dm.items
            .where((e) => e.status == DlStatus.completed)
            .toList();
      case _Filter.all:
        return dm.items;
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _visible;
    if (_folder != null &&
        !dm.items.any((e) =>
            e.status == DlStatus.completed && e.dirPath == _folder)) {
      _folder = null;
    }
    _sel.removeWhere((id) => !dm.items.any((e) => e.id == id));
    if (widget.library) {
      HomeScreen.libraryBusy.value = _folder != null || _selecting;
    }
    return PopScope(
      canPop: !_selecting && _folder == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        setState(() {
          if (_selecting) {
            _sel.clear();
          } else {
            _folder = null;
          }
        });
      },
      child: Scaffold(
      appBar: _selecting
          ? AppBar(
              leading: IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => setState(_sel.clear),
              ),
              title: Text(L10n.instance.isBn
                  ? '${_sel.length} টি বাছাই'
                  : '${_sel.length} selected'),
              actions: [
                IconButton(
                  tooltip: tr('Select all'),
                  icon: const Icon(Icons.select_all_rounded),
                  onPressed: _selectAll,
                ),
                IconButton(
                  tooltip: tr('Delete'),
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: _deleteSelected,
                ),
                const SizedBox(width: 4),
              ],
            )
          : (widget.tab || widget.library)
              ? null
              : AppBar(
        title: Text(widget.embedded ? tr('Downloads') : 'SDM'),
        actions: [
          // Browser icon and the three-dot menu are always there.
          IconButton.filledTonal(
            tooltip: tr('Browser'),
            icon: const Icon(Icons.public_rounded),
            // opened from the browser's Downloads entry: go back to it
            onPressed:
                widget.embedded ? () => Navigator.pop(context) : _openBrowser,
          ),
          _appMenu(),
          const SizedBox(width: 8),
        ],
      ),
      body: widget.tab
          ? SafeArea(bottom: false, child: _tabBody())
          : widget.library
              ? SafeArea(bottom: false, child: _listBody(items))
              : _listBody(items),
      floatingActionButton: (_selecting || widget.library)
          ? null
          : _AddLinkButton(onTap: _showAddSheet),
    ));
  }

  bool _hasAccess = true;
  bool _accessChecked = false;

  Future<void> _checkAccess() async {
    final ok = await dm.hasAllFilesAccess();
    if (mounted && ok != _hasAccess) setState(() => _hasAccess = ok);
  }

  Future<void> _allowAccess() async {
    final ok = await dm.askAllFilesAccess();
    if (!mounted) return;
    setState(() => _hasAccess = ok);
    if (ok) {
      final n = await dm.importExisting();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(n > 0
              ? (L10n.instance.isBn ? '$n টি ফাইল পাওয়া গেছে' : '$n files found')
              : tr('No earlier downloads found'))));
    }
  }

  Widget _accessBanner() {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: cs.primaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(children: [
        Icon(Icons.folder_open_rounded, color: cs.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
              tr('Allow access to all files to see the videos, songs and zip files you downloaded before'),
              style: const TextStyle(fontSize: 12.5, height: 1.3)),
        ),
        TextButton(onPressed: _allowAccess, child: const T('Allow')),
      ]),
    );
  }

  Widget _listBody(List<DownloadItem> items) {
    if (!_accessChecked) {
      _accessChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkAccess());
    }
    return Column(
        children: [
          const UpdateBanner(),
          if (!_hasAccess) _accessBanner(),
          if (widget.library && _folder != null) _folderBar() else _filters(),
          Expanded(
            child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOutCubic,
            child: KeyedSubtree(
            key: ValueKey(_folder),
            // Pull down to refresh, like Chrome.
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: items.isEmpty
                  ? LayoutBuilder(
                      builder: (context, box) => SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        child: SizedBox(
                          height: box.maxHeight,
                          child: _empty(),
                        ),
                      ),
                    )
                  : Builder(builder: (_) {
                      // "In progress" and "Completed" sections under All
                      final prog = [
                        for (final e in items)
                          if (e.status != DlStatus.completed) e
                      ];
                      final fin = [
                        for (final e in items)
                          if (e.status == DlStatus.completed) e
                      ];
                      final asFolders = widget.library &&
                          _folder == null &&
                          _filter != _Filter.active;
                      final inFolder = widget.library && _folder != null;
                      final byDir = <String, List<DownloadItem>>{};
                      if (asFolders) {
                        for (final e in fin) {
                          byDir.putIfAbsent(e.dirPath, () => []).add(e);
                        }
                      }
                      final folders = [
                        for (final k in byDir.keys) _Folder(k, byDir[k]!)
                      ]..sort((a, b) =>
                          a.name.toLowerCase().compareTo(b.name.toLowerCase()));
                      final entries = <Object>[
                        if (inFolder)
                          ...fin.where((e) => e.dirPath == _folder)
                        else if (asFolders) ...[
                          if (_filter == _Filter.all) ...prog,
                          ...folders,
                        ] else if (_filter == _Filter.all)
                          ...[...prog, ...fin]
                        else
                          ...items,
                      ];
                      return ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 100),
                        itemCount: entries.length,
                        itemBuilder: (_, i) {
                          final e = entries[i];
                          if (e is String) {
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
                              child: Text(tr(e).toUpperCase(),
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 1.1,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant)),
                            );
                          }
                          if (e is _Folder) return _folderRow(e);
                          final d = e as DownloadItem;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: TweenAnimationBuilder<double>(
                              key: ValueKey('t_${d.id}'),
                              tween: Tween(begin: 0, end: 1),
                              duration: const Duration(milliseconds: 260),
                              curve: Curves.easeOutCubic,
                              builder: (_, v, child) => Opacity(
                                opacity: v,
                                child: Transform.translate(
                                    offset: Offset(0, (1 - v) * 14),
                                    child: child),
                              ),
                              child: _tile(d),
                            ),
                          );
                        },
                      );
                    }),
            ),
            ),
            ),
          ),
        ],
      );
  }

  // ------------------------------------------------- Download tab (home)

  Future<void> _openInBrowser(String? input) async {
    final b = BrowserController.instance;
    if (input != null && input.trim().isNotEmpty) {
      b.newTab(url: BrowserController.resolveInput(input));
    }
    b.openScreen();
  }

  Widget _tabBody() {
    return Stack(children: [
      RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            const UpdateBanner(),
            HomeHero(
              onSubmit: (t) => _openInBrowser(t),
              onSite: (u) => _openInBrowser(u),
            ),
          ],
        ),
      ),
    ]);
  }

  Widget _folderBar() {
    final cs = Theme.of(context).colorScheme;
    final name = _folder!.split('/').where((e) => e.isNotEmpty).last;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 16, 8),
      child: Row(children: [
        IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => setState(() => _folder = null),
        ),
        Expanded(
          child: Text(name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface)),
        ),
      ]),
    );
  }

  Widget _folderRow(_Folder f) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final unseen = f.items.where((e) => !_seen.contains(e.id)).length;
    final n = f.items.length;
    final countText = L10n.instance.isBn
        ? '$n টি ফাইল'
        : (n == 1 ? '1 file' : '$n files');
    const vids = ['mp4', 'mkv', 'webm', 'avi', 'mov', '3gp'];
    final allVideo = f.items.every((e) =>
        vids.contains(e.fileName.split('.').last.toLowerCase()));
    final label = allVideo
        ? (L10n.instance.isBn
            ? '$n টি ভিডিও'
            : (n == 1 ? '1 video' : '$n videos'))
        : countText;
    final color = dark ? const Color(0xFF3B4452) : const Color(0xFFB9C4D6);
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => setState(() => _folder = f.path),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
        child: Row(children: [
          SizedBox(
            width: 84,
            height: 64,
            child: Stack(clipBehavior: Clip.none, children: [
              Positioned.fill(
                child: Icon(Icons.folder_rounded, size: 80, color: color),
              ),
              if (unseen > 0 && _seenLoaded)
                Positioned(
                  top: -4,
                  left: 0,
                  child: Container(
                    constraints:
                        const BoxConstraints(minWidth: 24, minHeight: 24),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                        color: Color(0xFFF43F5E), shape: BoxShape.circle),
                    child: Text('$unseen',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w800)),
                  ),
                ),
            ]),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(f.name,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w600,
                          height: 1.25)),
                  const SizedBox(height: 3),
                  Text(label,
                      style: TextStyle(
                          fontSize: 13.5, color: cs.onSurfaceVariant)),
                ]),
          ),
          Icon(Icons.chevron_right_rounded, color: cs.outline),
        ]),
      ),
    );
  }

  Widget _filters() {
    final cs = Theme.of(context).colorScheme;
    final nAll = dm.items.length;
    final nDone =
        dm.items.where((e) => e.status == DlStatus.completed).length;
    final nActive = nAll - nDone;
    Widget chip(String label, _Filter f, int n) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: ChoiceChip(
            label: Text('${tr(label)}  $n'),
            selected: _filter == f,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20)),
            onSelected: (_) => setState(() => _filter = f),
          ),
        );
    final on = dm.anyRunning;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                chip('All', _Filter.all, nAll),
                chip('Active', _Filter.active, nActive),
                chip('Completed', _Filter.completed, nDone),
              ]),
            ),
          ),
          // pause / resume everything
          if (dm.hasUnfinished)
            IconButton.filledTonal(
              tooltip: tr(on ? 'Downloads on' : 'Downloads off'),
              visualDensity: VisualDensity.compact,
              icon: Icon(on ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: on ? cs.primary : cs.onSurfaceVariant),
              onPressed: () => dm.setDownloadsOn(!on),
            ),
        ],
      ),
    );
  }

  Widget _empty() {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: cs.primaryContainer.withValues(alpha: 0.6),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.cloud_download_outlined,
                  size: 44, color: cs.primary),
            ),
            const SizedBox(height: 18),
            const T('No downloads here',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text(
              tr('Tap "Add link" to paste a file URL,\nor use the browser to find files.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(DownloadItem d) {
    final cs = Theme.of(context).colorScheme;
    final kind = FileKind.of(d.fileName);
    final done = d.status == DlStatus.completed;
    final running = d.status == DlStatus.downloading;
    final failed = d.status == DlStatus.failed;

    // left side under the bar: "15.3 MB of 6.0 GB"
    final sizeText = d.total > 0
        ? trOf(formatBytes(d.downloaded), formatBytes(d.total))
        : formatBytes(d.downloaded);
    // right side under the bar: "42%"
    final percent =
        d.total > 0 ? '${(d.progress * 100).toStringAsFixed(0)}%' : '…';

    String status;
    Color statusColor = cs.onSurfaceVariant;
    if (done) {
      status =
          '${tr('Completed')} · ${formatBytes(d.total > 0 ? d.total : d.downloaded)}';
      statusColor = const Color(0xFF16A34A);
    } else if (failed) {
      status = tr(d.error ?? 'Failed');
      statusColor = cs.error;
    } else if (d.status == DlStatus.paused || d.status == DlStatus.queued) {
      status = tr(dm.waitReason(d) ?? 'Paused');
    } else if (d.finishing) {
      status = tr('Finishing…');
    } else {
      status = '${formatBytes(d.speed)}/s · ${formatEta(d)}';
    }

    final nameStyle = const TextStyle(
        fontWeight: FontWeight.w700, fontSize: 15, height: 1.2);

    final isVideo = isVideoName(d.fileName);
    final isAudio = isAudioName(d.fileName);
    final isImage = isImageName(d.fileName);
    final isApk = isApkName(d.fileName);
    final sizeLabel = formatBytes(d.total > 0 ? d.total : d.downloaded);

    final selected = _sel.contains(d.id);

    if (!done) {
      // unfinished download: one compact row whose background fills from the
      // left as the download moves on
      // the app's own blue (not the pale tone of the theme), so the fill looks
      // the same as the logo and buttons in light and dark mode
      final dark = Theme.of(context).brightness == Brightness.dark;
      final tint = failed ? cs.error : AppTheme.seed;
      final accent = failed
          ? cs.error
          : (dark ? const Color(0xFF60A5FA) : AppTheme.seed);
      final p = d.total > 0 ? d.progress : 0.0;
      final pct = d.total > 0 ? '${(p * 100).floor()}%' : '…';
      final right = running && d.finishing
          ? tr('Finishing…')
          : running
          ? '${formatBytes(d.speed)}/s'
          : failed
              ? tr('Failed')
              : tr(dm.waitReason(d) ?? 'Paused');
      return Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        color: selected ? cs.primaryContainer : null,
        child: InkWell(
          onTap: _selecting ? () => _toggle(d) : null,
          onLongPress: () {
            HapticFeedback.mediumImpact();
            _toggle(d);
          },
          child: Stack(children: [
            Positioned.fill(
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: p),
                duration: const Duration(milliseconds: 700),
                curve: Curves.easeOutCubic,
                builder: (_, v, __) => Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: v.clamp(0.0, 1.0),
                    heightFactor: 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(colors: [
                          tint.withValues(alpha: dark ? 0.30 : 0.14),
                          tint.withValues(alpha: dark ? 0.62 : 0.34),
                        ]),
                        border: Border(
                            right: BorderSide(
                                color: accent, width: 2)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (running)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: FlowBar(
                    value: d.total > 0 ? d.progress : null,
                    running: true,
                    color: accent,
                    height: 3),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 7, 2, 9),
              child: Row(children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: tint.withValues(alpha: dark ? 0.32 : 0.14),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: selected
                      ? Icon(Icons.check_circle_rounded,
                          color: cs.primary, size: 26)
                      : Icon(kind.icon, color: accent, size: 24),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(cleanFileName(d.fileName),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14.5,
                              height: 1.2)),
                      const SizedBox(height: 2),
                      Text(
                          d.total > 0
                              ? '$pct  |  $sizeText'
                              : formatBytes(d.downloaded),
                          style: TextStyle(
                              fontSize: 13, color: cs.onSurfaceVariant)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(right,
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: failed ? cs.error : cs.onSurfaceVariant)),
                    if (running && !d.finishing)
                      Text(formatEta(d),
                          style: TextStyle(
                              fontSize: 12, color: cs.onSurfaceVariant)),
                  ],
                ),
                if (_selecting)
                  Checkbox(value: selected, onChanged: (_) => _toggle(d))
                else ...[
                  IconButton(
                    tooltip: running
                        ? tr('Pause')
                        : failed
                            ? tr('Retry')
                            : tr('Resume'),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                        running
                            ? Icons.pause_circle_outline_rounded
                            : failed
                                ? Icons.refresh_rounded
                                : Icons.play_circle_outline_rounded,
                        size: 30),
                    onPressed: () => running ? dm.pause(d) : dm.start(d),
                  ),
                  IconButton(
                    tooltip: tr('More'),
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.more_vert_rounded),
                    onPressed: () => _confirmRemove(d),
                  ),
                ],
              ]),
            ),
          ]),
        ),
      );
    }

    return Card(
      margin: EdgeInsets.zero,
      color: selected ? cs.primaryContainer : null,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: _selecting
            ? () => _toggle(d)
            : (done ? () => _openFile(d) : null),
        // long-press selects; tap more to select any number, delete together
        onLongPress: () {
          HapticFeedback.mediumImpact();
          _toggle(d);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 9, 2, 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (done && !selected && (isVideo || isAudio || isImage || isApk))
                    MediaThumb(path: d.savePath, size: 60, coverFile: d.thumb)
                  else
                    Container(
                      width: done ? 54 : 44,
                      height: done ? 54 : 44,
                      decoration: BoxDecoration(
                        color: kind.color.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: selected
                          ? Icon(Icons.check_circle_rounded,
                              color: cs.primary, size: 26)
                          : Icon(kind.icon,
                              color: kind.color, size: done ? 28 : 24),
                    ),
                  const SizedBox(width: 12),
                  // the full file name, up to three lines
                  Expanded(
                    child: done
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(cleanFileName(d.fileName),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: nameStyle),
                              const SizedBox(height: 2),
                              if (isVideo || isAudio)
                                // type icon, length and size, like a player list
                                Row(children: [
                                  Icon(kind.icon,
                                      size: 16, color: cs.onSurfaceVariant),
                                  const SizedBox(width: 6),
                                  MediaDuration(
                                      path: d.savePath,
                                      style: TextStyle(
                                          fontSize: 13,
                                          color: cs.onSurfaceVariant)),
                                  Text('  |  $sizeLabel',
                                      style: TextStyle(
                                          fontSize: 13,
                                          color: cs.onSurfaceVariant)),
                                ])
                              else if (isApk)
                                ApkLabel(
                                    path: d.savePath,
                                    fallback: sizeLabel,
                                    style: TextStyle(
                                        fontSize: 13,
                                        color: cs.onSurfaceVariant))
                              else
                                Text(status,
                                    style: TextStyle(
                                        fontSize: 13, color: statusColor)),
                            ],
                          )
                        : Text(cleanFileName(d.fileName),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: nameStyle),
                  ),
                  if (_selecting)
                    Checkbox(value: selected, onChanged: (_) => _toggle(d))
                  else if (done)
                    IconButton(
                      tooltip: tr('Open'),
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.open_in_new_rounded),
                      onPressed: () => _openFile(d),
                    )
                  else if (running)
                    IconButton.filledTonal(
                      tooltip: tr('Pause'),
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.pause_rounded),
                      onPressed: () => dm.pause(d),
                    )
                  else
                    IconButton.filledTonal(
                      tooltip: failed ? tr('Retry') : tr('Resume'),
                      visualDensity: VisualDensity.compact,
                      icon: Icon(failed
                          ? Icons.refresh_rounded
                          : Icons.play_arrow_rounded),
                      onPressed: () => dm.start(d),
                    ),
                  if (!_selecting)
                    IconButton(
                      tooltip: tr('More'),
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.more_vert_rounded),
                      onPressed: () => _confirmRemove(d),
                    ),
                ],
              ),
              if (!done) ...[
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    decoration: BoxDecoration(
                      color: (failed ? cs.error : kind.color)
                          .withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(sizeText,
                                style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700)),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 2),
                            decoration: BoxDecoration(
                              color: (failed ? cs.error : kind.color)
                                  .withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(percent,
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    color: failed ? cs.error : kind.color)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 9),
                      FlowBar(
                        value: d.total > 0 ? d.progress : (running ? null : 0),
                        running: running,
                        color: failed ? cs.error : kind.color,
                        height: 9,
                      ),
                      const SizedBox(height: 9),
                      Row(
                        children: [
                          Icon(
                              failed
                                  ? Icons.error_outline_rounded
                                  : running
                                      ? Icons.bolt_rounded
                                      : Icons.pause_circle_outline_rounded,
                              size: 16,
                              color: failed
                                  ? cs.error
                                  : running
                                      ? kind.color
                                      : cs.onSurfaceVariant),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(status,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12.5, color: statusColor)),
                          ),
                          if (!d.rangeSupported && d.total > 0)
                            T('Single stream · no resume',
                                style:
                                    TextStyle(fontSize: 11, color: cs.outline)),
                        ],
                      ),
                    ]),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// "Add link" button: bounces and the + turns into a × while the sheet is open.
class _AddLinkButton extends StatefulWidget {
  final Future<void> Function() onTap;
  const _AddLinkButton({required this.onTap});

  @override
  State<_AddLinkButton> createState() => _AddLinkButtonState();
}

class _AddLinkButtonState extends State<_AddLinkButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      reverseDuration: const Duration(milliseconds: 260));

  late final Animation<double> _turn = Tween<double>(begin: 0, end: 0.5)
      .animate(CurvedAnimation(parent: _c, curve: Curves.easeOutBack));

  bool _opening = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _tap() async {
    if (_opening) return;
    _opening = true;
    HapticFeedback.lightImpact();
    _c.forward(from: 0);
    await Future.delayed(const Duration(milliseconds: 220));
    await widget.onTap();
    if (mounted) await _c.reverse();
    _opening = false;
  }

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 650),
      curve: Curves.elasticOut,
      builder: (_, v, child) => Opacity(
        opacity: v.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, (1 - v) * 40),
          child: Transform.scale(scale: 0.4 + 0.6 * v, child: child),
        ),
      ),
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
                color: Colors.black.withValues(alpha: 0.22),
                blurRadius: 10,
                offset: const Offset(0, 5)),
          ],
        ),
        child: FloatingActionButton(
          heroTag: 'add_link',
          elevation: 0,
          focusElevation: 0,
          hoverElevation: 0,
          highlightElevation: 0,
          shape: const CircleBorder(),
          backgroundColor: Theme.of(context).colorScheme.primaryContainer,
          foregroundColor: Theme.of(context).colorScheme.onPrimaryContainer,
          tooltip: tr('Add link'),
          onPressed: _tap,
          child: RotationTransition(
              turns: _turn, child: const Icon(Icons.add_rounded, size: 30)),
        ),
      ),
    );
  }
}
