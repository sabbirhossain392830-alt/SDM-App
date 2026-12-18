import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// A resource the page requested (shown in "View Page Resources").
class ResourceEntry {
  final String url;
  final String type;
  const ResourceEntry(this.url, this.type);
}

/// A video or audio file / stream found on the page.
class MediaEntry {
  final String url;
  bool audio;
  final bool hls;
  String mime = ''; // Content-Type the server answered with
  int height; // 0 = unknown
  int bandwidth; // bits per second, 0 = unknown
  int size; // bytes, -1 = unknown
  double seconds; // 0 = unknown
  bool encrypted;
  bool live;
  bool separateAudio; // video whose sound is a separate stream
  bool file; // a plain file (zip, apk, pdf ...) found on the page
  String label;

  /// Referer that worked when the playlist was read ('' = none, null = page).
  String? referer;
  bool sizeAsked = false;

  MediaEntry(
    this.url, {
    this.audio = false,
    this.hls = false,
    this.height = 0,
    this.bandwidth = 0,
    this.size = -1,
    this.seconds = 0,
    this.encrypted = false,
    this.live = false,
    this.separateAudio = false,
    this.file = false,
    this.label = '',
    this.referer,
  });

  String _urlExt() {
    final last = Uri.tryParse(url)?.pathSegments.lastOrNull ?? '';
    return last.contains('.') ? last.split('.').last.toLowerCase() : '';
  }

  bool get downloadable => !encrypted && !live;

  String get ext {
    if (hls) return audio ? 'aac' : 'ts';
    if (audio && mime.startsWith('audio/')) {
      final urlExt = _urlExt();
      const audioExts = {'mp3', 'm4a', 'aac', 'ogg', 'opus', 'wav', 'flac', 'weba'};
      if (!audioExts.contains(urlExt)) {
        const m = {
          'audio/mpeg': 'mp3', 'audio/mp3': 'mp3', 'audio/mp4': 'm4a',
          'audio/x-m4a': 'm4a', 'audio/aac': 'aac', 'audio/ogg': 'ogg',
          'audio/opus': 'opus', 'audio/wav': 'wav', 'audio/x-wav': 'wav',
          'audio/flac': 'flac', 'audio/webm': 'weba',
        };
        final r = m[mime];
        if (r != null) return r;
      }
    }
    final last = Uri.tryParse(url)?.pathSegments.lastOrNull ?? '';
    final e = last.contains('.') ? last.split('.').last.toLowerCase() : '';
    if (e.isNotEmpty && e.length <= 5) return e;
    return audio ? 'mp3' : 'mp4';
  }
}

/// One browser tab. Owns its own WebView controller, so every tab keeps an
/// independent navigation history. Extends [ChangeNotifier] so the toolbar and
/// the tabs drawer can follow the tab live.
class BrowserTab extends ChangeNotifier {
  BrowserTab({
    required this.id,
    String? url,
    this.windowId,
    String title = '',
    bool showHome = true,
    this.incognito = false,
  })  : pendingUrl = url,
        _url = url ?? '',
        _title = title,
        _showHome = showHome && windowId == null;

  final String id;

  /// Private tab: no history, not restored next time, no cache.
  final bool incognito;

  /// Set when an http link was opened as https; if https fails, http is used.
  String? upgradedFrom;

  /// Set when the tab was opened by a page (target=_blank / window.open).
  int? windowId;

  /// The tab this one was opened from (Back / close returns there).
  String? openerId;

  /// URL the WebView is created with. `null` = no WebView yet (home page).
  String? pendingUrl;

  /// True once a WebView should exist for this tab.
  bool wantsWebView = false;

  /// Tabs restored from the last session keep their address but get a WebView
  /// only when first opened: the app starts faster and uses less memory.
  bool activated = false;

  /// Bumped to build a brand-new WebView (render process died / page black).
  int nonce = 0;

  /// Pages visited before the WebView's own history starts (restored from the
  /// last session), so Back still goes to the earlier link after a restart.
  List<String> prefix = [];

  /// The WebView's own history urls, as of the last finished load.
  List<String> histUrls = [];

  /// Throw the WebView away and build it again on the current address.
  void revive() {
    if (_url.isEmpty) return;
    controller = null;
    findController = null;
    pendingUrl = _url;
    wantsWebView = true;
    activated = true;
    isLoading = true;
    error = null;
    everLoaded = false;
    nonce++;
    notifyListeners();
  }

  /// The WebView's own User-Agent, asked once (used when fetching its media).
  String? userAgent;

  InAppWebViewController? controller;
  FindInteractionController? findController;

  String _url;
  String _title;
  Uint8List? favicon;
  int progress = 0;
  bool isLoading = false;
  Uint8List? thumb; // small picture of the page for the tab grid
  bool adsOff = false; // ad blocking is switched off for this tab's site
  int scrollY = 0; // where the person is on the page
  int restoreY = 0; // scroll to this once the restored page has loaded
  Timer? thumbTimer;
  bool fastBack = false; // cache-first mode is on for a Back navigation
  bool everLoaded = false; // the first page of this WebView has shown
  bool canGoBack = false;
  bool canGoForward = false;
  String? error;
  bool _showHome;

  // find in page
  int findActive = 0;
  int findTotal = 0;

  final List<ResourceEntry> resources = [];
  final List<MediaEntry> media = [];

  String get url => _url;
  String get title => _title;
  bool get showHome => _showHome;
  bool get hasWebView => wantsWebView || pendingUrl != null || windowId != null;
  bool get isSecure => _url.startsWith('https://');
  bool get isHttp => _url.startsWith('http://');

  String get host {
    final u = Uri.tryParse(_url);
    final h = u?.host ?? '';
    return h.startsWith('www.') ? h.substring(4) : h;
  }

  String get displayTitle {
    if (_showHome && !hasWebView) return 'New tab';
    if (_title.trim().isNotEmpty) return _title.trim();
    if (host.isNotEmpty) return host;
    return isLoading ? 'Loading…' : 'New tab';
  }

  void update(VoidCallback fn) {
    fn();
    notifyListeners();
  }

  void setUrl(String u) {
    if (u == _url) return;
    final oldHost = host;
    _url = u;
    if (host != oldHost) favicon = null;
    notifyListeners();
  }

  void setTitle(String t) {
    _title = t;
    notifyListeners();
  }

  void setShowHome(bool v) {
    _showHome = v;
    notifyListeners();
  }

  void addResource(String url, String type) {
    if (resources.length >= 600) resources.removeAt(0);
    resources.add(ResourceEntry(url, type));
    // no notify: resources are read on demand
  }

  /// Called when the owning screen goes away; WebViews are destroyed with it.
  void detach() {
    controller = null;
    findController = null;
    windowId = null; // a popup WebView cannot be re-created from its window id
    if (_url.isNotEmpty) {
      pendingUrl = _url;
      wantsWebView = true;
    }
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    thumbTimer?.cancel();
    super.dispose();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'url': _url,
        'title': _title,
        'showHome': _showHome,
        'sy': scrollY,
        'trail': [
          ...prefix,
          if (histUrls.length > 1) ...histUrls.take(histUrls.length - 1),
        ].reversed.take(30).toList().reversed.toList(),
      };
}
