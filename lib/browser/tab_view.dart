import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'browser_controller.dart';
import 'browser_tab.dart';
import 'download_prompt.dart';
import '../screens/home_hero.dart';
import 'link_menu.dart';
import 'page_dialogs.dart';
import '../l10n.dart';
import 'external_link.dart';

/// Renders one tab: its WebView (kept alive underneath), the homepage overlay
/// and the error page.
class TabView extends StatelessWidget {
  final BrowserTab tab;
  final BrowserController browser;
  final void Function(DownloadRequest) onDownload;

  const TabView({
    super.key,
    required this.tab,
    required this.browser,
    required this.onDownload,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: tab,
      builder: (context, _) {
        // the tab on screen always gets its WebView (restored tabs too)
        if (browser.current == tab) tab.activated = true;
        return Stack(
          children: [
            if (tab.hasWebView && tab.activated)
              Positioned.fill(
                child: _WebHost(
                  key: ValueKey('host_${tab.id}_${tab.nonce}'),
                  tab: tab,
                  browser: browser,
                  onDownload: onDownload,
                ),
              ),
            // a tab that is still opening its first page: a calm cover with
            // the site name instead of a white (or flashing) blank
            Positioned.fill(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: (!tab.showHome &&
                        tab.error == null &&
                        !tab.everLoaded &&
                        (tab.isLoading || tab.thumb != null) &&
                        tab.url.startsWith('http') &&
                        (tab.thumb != null || tab.progress < 60))
                    ? _OpeningCover(key: const ValueKey('cover'), tab: tab)
                    : const IgnorePointer(
                        key: ValueKey('nocover'), child: SizedBox.shrink()),
              ),
            ),
            if (tab.error != null && !tab.showHome)
              Positioned.fill(child: _ErrorView(tab: tab, browser: browser)),
            if (tab.showHome)
              Positioned.fill(
                child: ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: SafeArea(
                    child: SingleChildScrollView(
                      child: HomeHero(
                        showShortcuts: true,
                        hint: tr('Search or type a URL'),
                        onSubmit: (t) async {
                          if (t.isEmpty) return;
                          await browser.navigate(t, tab: tab);
                        },
                        onSite: (u) => browser.navigate(u, tab: tab),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Creates the InAppWebView exactly once per tab, so rebuilding the UI (drawer,
/// menu, toolbar) never recreates the WebView or loses the page.
class _WebHost extends StatefulWidget {
  final BrowserTab tab;
  final BrowserController browser;
  final void Function(DownloadRequest) onDownload;

  const _WebHost({
    super.key,
    required this.tab,
    required this.browser,
    required this.onDownload,
  });

  @override
  State<_WebHost> createState() => _WebHostState();
}

class _WebHostState extends State<_WebHost> with WidgetsBindingObserver {
  late final Widget _web;
  late final PullToRefreshController _pull;

  BrowserTab get tab => widget.tab;
  BrowserController get browser => widget.browser;

  static const _fileExt = {
    'zip', 'rar', '7z', 'tar', 'gz', 'iso', 'apk', 'pdf', 'exe', 'msi', 'dmg',
    'torrent', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'epub', 'mp3',
    'm4a', 'aac', 'wav', 'flac', 'ogg', 'mp4', 'mkv', 'webm', 'avi', 'mov',
    '3gp',
  };

  bool _looksLikeFile(Uri u) {
    if (u.pathSegments.isEmpty) return false;
    final last = u.pathSegments.last;
    if (!last.contains('.')) return false;
    return _fileExt.contains(last.split('.').last.toLowerCase());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (browser.current != tab) return;
    // a page that failed (no internet) tries again when the person comes back
    if (tab.error != null &&
        tab.error != gamblingBlockedMsg &&
        tab.controller != null) {
      tab.update(() => tab.error = null);
      tab.controller!.reload();
      return;
    }
    _probe();
  }

  /// After a long time in the background Android may kill the page: if the
  /// WebView no longer answers, build it again.
  Future<void> _probe() async {
    final c = tab.controller;
    if (c == null || tab.showHome) return;
    try {
      c.resume();
      await c
          .evaluateJavascript(source: '1')
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      if (mounted && tab.controller == c) tab.revive();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wasCapture = browser.captureMedia;
    browser.addListener(_onBrowser);

    tab.findController = FindInteractionController(
      onFindResultReceived:
          (controller, activeMatchOrdinal, numberOfMatches, isDoneCounting) {
        tab.update(() {
          tab.findActive = activeMatchOrdinal;
          tab.findTotal = numberOfMatches;
        });
      },
    );

    final usePopupWindow = tab.windowId != null;

    // Pull the page down to reload it, like Chrome.
    _pull = PullToRefreshController(
      settings: PullToRefreshSettings(
        color: const Color(0xFF3B82F6),
        backgroundColor: Colors.white,
      ),
      onRefresh: () async {
        final c = tab.controller;
        if (c == null) {
          await _pull.endRefreshing();
          return;
        }
        final failed = tab.error != null;
        tab.update(() => tab.error = null);
        // a page that never loaded has nothing to reload: open its address
        final cur = await c.getUrl();
        if (failed || cur == null || cur.toString() == 'about:blank') {
          if (tab.url.startsWith('http')) {
            await c.loadUrl(urlRequest: URLRequest(url: WebUri(tab.url)));
          } else {
            await _pull.endRefreshing();
          }
        } else {
          await c.reload();
        }
        // never leave the spinner stuck
        Future.delayed(const Duration(seconds: 20), () {
          if (mounted) _pull.endRefreshing();
        });
      },
    );

    _web = InAppWebView(
      key: ValueKey('wv_${tab.id}'),
      windowId: tab.windowId,
      pullToRefreshController: _pull,
      initialUrlRequest: (!usePopupWindow && tab.pendingUrl != null)
          ? URLRequest(url: WebUri(_startUrl()))
          : null,
      initialSettings: browser.webSettings(incognito: tab.incognito),
      findInteractionController: tab.findController,
      initialUserScripts: UnmodifiableListView<UserScript>([
        UserScript(
          source: _hookJs,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          // players inside iframes are found too
          forMainFrameOnly: false,
        ),
        UserScript(
          source: _warmJs,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: true,
        ),
        UserScript(
          source: _pullJs,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: true,
        ),
      ]),
      onWebViewCreated: (c) {
        tab.controller = c;
        // pull-to-refresh only when the touch is on something already at its top
        c.addJavaScriptHandler(
          handlerName: 'drom_pull',
          callback: (args) {
            final ok = args.isEmpty || args.first == true;
            try {
              _pull.setEnabled(ok);
            } catch (_) {}
            return null;
          },
        );
        // instant feedback on a link tap, before the page has answered
        c.addJavaScriptHandler(
          handlerName: 'drom_tap',
          callback: (args) {
            if (!mounted || tab.isLoading) return null;
            tab.update(() {
              tab.isLoading = true;
              tab.progress = 5;
            });
            Future.delayed(const Duration(milliseconds: 2500), () {
              // the page never started loading (script handled the tap)
              if (mounted && tab.isLoading && tab.progress <= 5) {
                tab.update(() => tab.isLoading = false);
              }
            });
            return null;
          },
        );
        c.addJavaScriptHandler(
          handlerName: 'drom_media',
          callback: (args) {
            if (browser.captureMedia && args.isNotEmpty) _takeMedia(args.first);
            return null;
          },
        );
      },
      onLoadStart: (c, url) {
        if (url != null && browser.isGamblingHost(url.host)) {
          c.stopLoading();
          tab.update(() {
            tab.error = gamblingBlockedMsg;
            tab.isLoading = false;
          });
          return;
        }
        if (browser.darkPages) c.evaluateJavascript(source: BrowserController.darkOnJs);
        browser.showBar(); // a new page starts with the bar in view
        // sites with the ad block switched off get their own settings
        if (url != null && browser.blockAds) {
          final off = browser.adsAllowedFor(url.host);
          if (off != tab.adsOff) {
            tab.adsOff = off;
            c.setSettings(
                settings: browser.webSettings(
                    incognito: tab.incognito, adsOff: off));
          }
        }
        if (url != null) tab.setUrl(url.toString());
        if (tab.incognito && url != null) {
          browser.noteIncognitoPage(url.toString());
        }
        tab.update(() {
          tab.isLoading = true;
          tab.progress = 5;
          tab.error = null;
          tab.resources.clear();
          tab.media.clear();
        });
      },
      onProgressChanged: (c, p) {
        // Each update rebuilds the toolbar and tab views: do it in steps,
        // not for every single percent, so scrolling and loading stay smooth.
        if (p >= 100) _pull.endRefreshing();
        if (p >= 100 || p < tab.progress || p - tab.progress >= 8) {
          tab.update(() {
            tab.progress = p;
            tab.isLoading = p < 100;
          });
        }
      },
      // the first picture of the page is on screen: the cover can go
      onPageCommitVisible: (c, url) {
        if (!tab.everLoaded) tab.update(() => tab.everLoaded = true);
      },
      onScrollChanged: (c, x, y) {
        if (browser.current == tab) browser.onPageScroll(y);
        if (tab.everLoaded) tab.scrollY = y;
        if (!tab.incognito) {
          // when scrolling stops, keep a fresh picture and the position
          tab.thumbTimer?.cancel();
          tab.thumbTimer = Timer(const Duration(milliseconds: 1500), () async {
            if (!mounted || browser.current != tab || !browser.visible.value) return;
            await browser.captureThumb(tab);
            browser.saveTabs();
          });
        }
      },
      onUpdateVisitedHistory: (c, url, isReload) {
        if (url != null) tab.setUrl(url.toString());
        browser.refreshNavState(tab);
      },
      onTitleChanged: (c, title) {
        if (title != null) tab.setTitle(title);
      },
      onReceivedIcon: (c, Uint8List icon) {
        tab.update(() => tab.favicon = icon);
        browser.rememberIcon(tab.url, icon);
      },
      onRenderProcessGone: (c, detail) {
        if (mounted) tab.revive();
      },
      onLoadStop: (c, url) async {
        if (browser.darkPages) c.evaluateJavascript(source: BrowserController.darkOnJs);
        if (url != null) tab.setUrl(url.toString());
        tab.upgradedFrom = null; // the https page loaded fine
        final title = await c.getTitle();
        if (title != null && title.isNotEmpty) tab.setTitle(title);
        tab.update(() {
          tab.isLoading = false;
          tab.progress = 100;
        });
        tab.everLoaded = true;
        _pull.endRefreshing();
        if (tab.fastBack) {
          // Back is done: normal cache rules again for the next page
          tab.fastBack = false;
          try {
            c.setSettings(
                settings:
                    InAppWebViewSettings(cacheMode: CacheMode.LOAD_DEFAULT));
          } catch (_) {}
        }
        // one picture of each page for the tab grid
        if (tab.restoreY > 0) {
          // back to where the person was before the app was closed
          final y = tab.restoreY;
          tab.restoreY = 0;
          c.scrollTo(x: 0, y: y, animated: false);
          Future.delayed(const Duration(milliseconds: 700),
              () => c.scrollTo(x: 0, y: y, animated: false));
        }
        if (!tab.incognito) {
          Future.delayed(const Duration(milliseconds: 1800), () async {
            if (mounted && browser.current == tab && browser.visible.value) {
              await browser.captureThumb(tab);
              browser.saveTabs();
            }
          });
        }
        await browser.refreshNavState(tab);
        try {
          final h = await c.getCopyBackForwardList();
          tab.histUrls = [
            for (final e in h?.list ?? const <WebHistoryItem>[])
              if (e.url != null) e.url.toString()
          ];
        } catch (_) {}
        browser.addHistory(tab);
        browser.saveTabs();
        if (browser.captureMedia) {
          _scanMedia(c);
          _scanLater(c);
        }
      },
      onReceivedError: (c, request, error) {
        if (!(request.isForMainFrame ?? false)) return;
        _pull.endRefreshing();
        final d = error.description;
        if (d.contains('ERR_ABORTED')) return; // e.g. a download took over
        // https did not work on this site: use the http address instead
        if (tab.upgradedFrom != null) {
          browser.fallbackToHttp(tab);
          return;
        }
        tab.update(() {
          tab.error = friendlyPageError(d);
          tab.isLoading = false;
        });
      },
      onDownloadStartRequest: (c, req) {
        widget.onDownload(DownloadRequest(
          url: req.url.toString(),
          fileName: req.suggestedFilename,
          mimeType: req.mimeType,
          size: req.contentLength > 0 ? req.contentLength : null,
          userAgent: req.userAgent,
          referer: tab.url,
        ));
      },
      shouldOverrideUrlLoading: (c, action) async {
        final u = action.request.url;
        if (u == null) return NavigationActionPolicy.ALLOW;
        final scheme = u.scheme;
        if (scheme == 'http' || scheme == 'https') {
          final uri = Uri.tryParse(u.toString());
          // betting / casino sites never open
          if (action.isForMainFrame &&
              uri != null &&
              browser.isGamblingHost(uri.host)) {
            tab.update(() {
              tab.error = gamblingBlockedMsg;
              tab.isLoading = false;
            });
            return NavigationActionPolicy.CANCEL;
          }
          // an ad network trying to take over the tab: stopped
          if (browser.blockAds &&
              action.isForMainFrame &&
              uri != null &&
              action.hasGesture != true &&
              browser.isAdHost(uri.host)) {
            return NavigationActionPolicy.CANCEL;
          }
          // http links open as https; if that fails the page falls back to http
          if (action.isForMainFrame && scheme == 'http') {
            final up = browser.upgradeUrl(u.toString());
            if (up != null) {
              tab.upgradedFrom = u.toString();
              c.loadUrl(urlRequest: URLRequest(url: WebUri(up)));
              return NavigationActionPolicy.CANCEL;
            }
          }
          if ((action.isForMainFrame) && uri != null && _looksLikeFile(uri)) {
            widget.onDownload(DownloadRequest(
              url: u.toString(),
              userAgent: null,
              referer: tab.url,
            ));
            return NavigationActionPolicy.CANCEL;
          }
          return NavigationActionPolicy.ALLOW;
        }
        const ok = {'about', 'data', 'blob', 'javascript', 'file'};
        if (ok.contains(scheme)) return NavigationActionPolicy.ALLOW;
        // another app's link: only after a real tap (ads redirect by script)
        if (action.hasGesture == true &&
            action.isForMainFrame &&
            scheme != 'content' &&
            mounted) {
          openInOtherApp(context, u.toString()).then((fb) {
            if (fb != null && mounted) {
              tab.controller?.loadUrl(urlRequest: URLRequest(url: WebUri(fb)));
            }
          });
        }
        return NavigationActionPolicy.CANCEL;
      },
      onCreateWindow: (c, action) async {
        // a page that opens windows by itself (ad pop-ups) gets none; links the
        // person taps (target=_blank) still open in a new tab
        if (action.hasGesture == false) return false;
        browser.newTab(windowId: action.windowId, incognito: tab.incognito);
        return true;
      },
      onCloseWindow: (c) => browser.closeTabById(tab.id),
      onJsAlert: (c, r) async =>
          mounted ? pageAlert(context, r) : null,
      onJsConfirm: (c, r) async =>
          mounted ? pageConfirm(context, r) : null,
      onJsPrompt: (c, r) async =>
          mounted ? pagePrompt(context, r) : null,
      onPermissionRequest: (c, r) async => mounted
          ? pagePermission(context, r)
          : PermissionResponse(
              resources: r.resources, action: PermissionResponseAction.DENY),
      onGeolocationPermissionsShowPrompt: (c, origin) async => mounted
          ? pageLocation(context, origin)
          : GeolocationPermissionShowPromptResponse(
              origin: origin, allow: false, retain: false),
      onReceivedServerTrustAuthRequest: (c, ch) async =>
          mounted ? pageSslError(context, ch) : null,
      // a video taken full screen turns the phone sideways, like Chrome
      onEnterFullscreen: (c) => SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]),
      onExitFullscreen: (c) =>
          SystemChrome.setPreferredOrientations(DeviceOrientation.values),
      onReceivedHttpAuthRequest: (c, ch) async =>
          mounted ? pageLogin(context, ch) : null,
      onLongPressHitTestResult: (c, hit) {
        final type = hit.type;
        final extra = hit.extra ?? '';
        final isImage = type == InAppWebViewHitTestResultType.IMAGE_TYPE;
        final isLink = type == InAppWebViewHitTestResultType.SRC_ANCHOR_TYPE ||
            type == InAppWebViewHitTestResultType.SRC_IMAGE_ANCHOR_TYPE;
        if (!(isImage || isLink) || !mounted) return;
        final lower = extra.toLowerCase();
        if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
          return;
        }
        showLinkMenu(
          context,
          browser: browser,
          url: extra,
          isImage: isImage,
          referer: tab.url,
          onDownload: widget.onDownload,
        );
      },
      onLoadResource: (c, r) {
        final url = r.url?.toString();
        if (url == null || url.startsWith('data:')) return;
        tab.addResource(url, r.initiatorType ?? 'resource');
        if (browser.captureMedia && browser.isCapturableMedia(url)) {
          browser.addMedia(tab, url);
        }
      },
    );
  }

  /// The address a new WebView starts with (http becomes https when allowed).
  String _startUrl() {
    final u = tab.pendingUrl!;
    final up = browser.upgradeUrl(u);
    if (up == null) return u;
    tab.upgradedFrom = u;
    return up;
  }

  // Reads every <video>/<audio> (and their <source> tags) on the page, with
  // the picture height when the page tells it.
  static const _scanJs = '''
(function(){
  var out=[];
  function num(x){var n=parseInt((x||'').toString().replace(/[^0-9]/g,''));return n>0&&n<10000?n:0;}
  document.querySelectorAll('video,audio').forEach(function(e){
    var k=e.tagName.toLowerCase();
    var s=e.currentSrc||e.src;
    // a <video> that has sound but no picture is a song
    if(k==='video'&&e.readyState>=1&&!e.videoWidth) k='audio';
    if(s) out.push({u:s,k:k,h:e.videoHeight||0});
    e.querySelectorAll('source').forEach(function(x){
      if(x.src) out.push({u:x.src,k:k,h:num(x.getAttribute('size')||x.getAttribute('res')||x.getAttribute('data-res')||x.getAttribute('label')||x.getAttribute('title'))});
    });
  });
  try{
    // links to archives, apps and documents on the page
    var fx=/\\.(zip|rar|7z|tar|gz|tgz|bz2|xz|iso|apk|xapk|apkm|pdf|docx?|xlsx?|pptx?|epub|torrent|exe|msi|dmg|csv)(\\?|#|\$)/i;
    var fn=0;
    document.querySelectorAll('a[href]').forEach(function(a){
      if(fn>=60) return;
      var h=a.href||'';
      if(fx.test(h)){ out.push({u:h,k:'file',h:0}); fn++; }
    });
  }catch(x){}
  try{
    performance.getEntriesByType('resource').forEach(function(r){
      if(r.initiatorType==='audio'||r.initiatorType==='video') out.push({u:r.name,k:r.initiatorType,h:0});
    });
  }catch(x){}
  return out;
})()
''';

  // Tells Flutter as soon as a player starts, so the media button shows up
  // at once (not only after the page finished loading).
  static const _hookJs = '''
(function(){
  // a hidden page (browser not on screen) stops its media
  document.addEventListener('visibilitychange',function(){
    if(!document.hidden) return;
    try{ document.querySelectorAll('video,audio').forEach(function(e){try{e.pause();}catch(x){}}); }catch(x){}
  },true);
})();
(function(){
  if(window.__dromHook) return; window.__dromHook=true;
  function send(e){
    try{
      var v=e.target; if(!v||!v.tagName) return;
      var k=v.tagName.toLowerCase(); if(k!=='video'&&k!=='audio') return;
      var s=v.currentSrc||v.src; if(!s) return;
      if(k==='video'&&v.readyState>=1&&!v.videoWidth) k='audio';
      window.flutter_inappwebview.callHandler('drom_media',{u:s,k:k,h:v.videoHeight||0});
    }catch(x){}
  }
  ['play','playing','loadedmetadata','loadeddata'].forEach(function(n){
    document.addEventListener(n,send,true);
  });
  // players made in script (new Audio(...) or a media element that is never
  // put in the page) do not send page events: catch them when they play
  try{
    var op=HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play=function(){
      try{
        var el=this;
        send({target:el});
        el.addEventListener('loadedmetadata',function(){send({target:el});},{once:true});
      }catch(x){}
      return op.apply(this,arguments);
    };
  }catch(x){}
  // players that fetch their stream by script (HLS / mp4 / audio): report the
  // address as soon as the request is made
  var re=/\\.(m3u8|mp4|webm|mkv|m4v|mov|flv|wmv|ogv|f4v|mp3|m4a|aac|ogg|opus|wav|flac|wma|amr)(\\?|#|\$)/i;
  function seen(u){
    try{
      if(!u||typeof u!=='string') return;
      var a=new URL(u,location.href).href;
      if(!re.test(a)) return;
      var m=a.match(/\\.(mp3|m4a|aac|ogg|opus|wav|flac)(\\?|#|\$)/i);
      window.flutter_inappwebview.callHandler('drom_media',{u:a,k:m?'audio':'video',h:0});
    }catch(x){}
  }
  // streams whose address has no .mp4/.mp3 ending: the server's answer
  // (Content-Type video/* or audio/*) tells what it is
  var ctN=0;
  function byType(ct,u){
    try{
      if(!ct||!u||ctN>=12) return;
      ct=String(ct).toLowerCase();
      var a=new URL(u,location.href).href;
      if(/\\.(m4s|ts|cmfv|cmfa|aac|vtt|srt|jpg|png|webp|gif)(\\?|#|\$)/i.test(a)) return;
      if(/mp2t|segment|mp4-dash/.test(ct)) return;
      var aud=/^audio\//.test(ct);
      if(aud||/^video\//.test(ct)||/mpegurl/.test(ct)){
        ctN++;
        window.flutter_inappwebview.callHandler('drom_media',{u:a,k:aud?'audio':'video',h:0});
      }
    }catch(x){}
  }
  // an HLS playlist is recognised by its first line, whatever its address
  var plN=0;
  function byBody(rt,txt,u){
    try{
      if(plN>=12||!u) return;
      if(rt!==''&&rt!=='text') return;
      if(!txt||String(txt).slice(0,7)!=='#EXTM3U') return;
      plN++;
      var a=new URL(u,location.href).href;
      window.flutter_inappwebview.callHandler('drom_media',{u:a,k:'video',h:0,hls:true});
    }catch(x){}
  }
  try{
    var xo=XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open=function(m,u){
      seen(u);
      var self=this, uu=u;
      try{
        this.addEventListener('readystatechange',function(){
          if(self.readyState===2) byType(self.getResponseHeader('content-type'),uu);
          if(self.readyState===4&&(self.responseType===''||self.responseType==='text')) byBody('text',self.responseText,uu);
        });
      }catch(x){}
      return xo.apply(this,arguments);
    };
    var fo=window.fetch;
    if(fo) window.fetch=function(r){
      var u=null;
      try{u=(typeof r==='string')?r:(r&&r.url); seen(u);}catch(x){}
      var p=fo.apply(this,arguments);
      try{
        return p.then(function(resp){
          try{byType(resp.headers.get('content-type'),resp.url||u);}catch(x){}
          try{
            var cl=parseInt(resp.headers.get('content-length')||'0');
            var ct=(resp.headers.get('content-type')||'').toLowerCase();
            if(cl>0&&cl<300000&&!/^(image|video|audio|font)\//.test(ct)&&!/json|html|css|javascript|xml/.test(ct)){
              var ru=resp.url||u;
              resp.clone().text().then(function(t){byBody('text',t,ru);}).catch(function(){});
            }
          }catch(x){}
          return resp;
        });
      }catch(x){return p;}
    };
  }catch(x){}
})();
''';

  /// Tells the app whether a touch started on something that is already at
  /// its very top (the page and every scrolling box under the finger). Only
  /// then may pulling down refresh the page, so it works wherever it should
  /// and never fires while a list inside the page is being scrolled back up.
  /// The moment a finger touches a link, the connection to its site starts
  /// (DNS + TLS), so the page opens sooner when the tap completes.
  static const _warmJs = r'''
(function(){
  if(window.__sdmWarm) return; window.__sdmWarm=1;
  var seen={};
  addEventListener('touchstart',function(e){
    try{
      var a=e.target&&e.target.closest?e.target.closest('a[href]'):null;
      if(!a) return;
      var u=new URL(a.href,location.href);
      if(u.protocol!=='https:'&&u.protocol!=='http:') return;
      if(u.origin===location.origin||seen[u.origin]) return;
      seen[u.origin]=1;
      var l=document.createElement('link');
      l.rel='preconnect'; l.href=u.origin;
      (document.head||document.documentElement).appendChild(l);
    }catch(x){}
  },{passive:true,capture:true});
  // no 300 ms wait on taps; pinch zoom stays
  try{
    var st=document.createElement('style');
    st.textContent='a,button,input,select,label,summary,[role=button],[onclick]{touch-action:manipulation;-webkit-tap-highlight-color:transparent}';
    (document.head||document.documentElement).appendChild(st);
  }catch(x){}
  // the moment a link is tapped the app shows that the page is opening
  addEventListener('click',function(e){
    try{
      if(e.defaultPrevented) return;
      var a=e.target&&e.target.closest?e.target.closest('a[href]'):null;
      if(!a||(a.target&&a.target!=='_self')||a.hasAttribute('download')) return;
      var u=new URL(a.href,location.href);
      if(u.protocol!=='https:'&&u.protocol!=='http:') return;
      if(u.href.split('#')[0]===location.href.split('#')[0]) return;
      window.flutter_inappwebview.callHandler('drom_tap');
    }catch(x){}
  },false);
})();
''';

  static const _pullJs = r'''
(function(){
  if(window.__sdmPull) return; window.__sdmPull=1;
  var last=null;
  function atTop(el){
    try{
      while(el && el!==document.documentElement && el!==document.body){
        if(el.nodeType===1 && el.scrollHeight>el.clientHeight+1){
          var o=getComputedStyle(el).overflowY;
          if((o==='auto'||o==='scroll'||o==='overlay') && el.scrollTop>0) return false;
        }
        el=el.parentElement;
      }
      var se=document.scrollingElement||document.documentElement;
      return ((se&&se.scrollTop)||window.pageYOffset||0)<=0;
    }catch(e){return true;}
  }
  function send(v){
    if(v===last) return; last=v;
    try{window.flutter_inappwebview.callHandler('drom_pull',v);}catch(e){}
  }
  addEventListener('touchstart',function(e){send(atTop(e.target));},{passive:true,capture:true});
})();
''';

  void _takeMedia(dynamic e) {
    if (e is! Map) return;
    final u = e['u'];
    if (u is! String || u.isEmpty) return;
    final k = e['k'] == 'audio' ? 'audio' : (e['k'] == 'file' ? 'file' : 'video');
    final h = (e['h'] is num) ? (e['h'] as num).toInt() : 0;
    browser.addMedia(tab, u, element: k, height: h, hls: e['hls'] == true);
  }

  Future<void> _scanMedia(InAppWebViewController c) async {
    try {
      final res = await c.evaluateJavascript(source: _scanJs);
      if (res is List) {
        for (final e in res) {
          _takeMedia(e);
        }
      }
    } catch (_) {}
  }

  /// Players often start late: look again a few times after the page loads.
  void _scanLater(InAppWebViewController c) {
    for (final s in const [1, 3, 8, 16]) {
      Future.delayed(Duration(seconds: s), () {
        if (mounted && browser.captureMedia && tab.controller == c) {
          _scanMedia(c);
        }
      });
    }
  }

  bool _wasCapture = false;

  /// Capture was just switched on: look at the page that is already open.
  void _onBrowser() {
    final now = browser.captureMedia;
    if (now && !_wasCapture && browser.current == tab) {
      final c = tab.controller;
      if (c != null && !tab.showHome) {
        _scanMedia(c);
        _scanLater(c);
      }
    }
    _wasCapture = now;
  }

  @override
  void dispose() {
    browser.removeListener(_onBrowser);
    WidgetsBinding.instance.removeObserver(this);
    tab.controller = null;
    try {
      tab.findController?.dispose();
    } catch (_) {}
    tab.findController = null;
    try {
      _pull.dispose();
    } catch (_) {}
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _web;
}

class _ErrorView extends StatelessWidget {
  final BrowserTab tab;
  final BrowserController browser;
  const _ErrorView({required this.tab, required this.browser});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    void retry() {
      tab.update(() => tab.error = null);
      final c = tab.controller;
      if (c == null) return;
      if (tab.url.startsWith('http')) {
        c.loadUrl(urlRequest: URLRequest(url: WebUri(tab.url)));
      } else {
        c.reload();
      }
    }

    return RefreshIndicator(
      onRefresh: () async => retry(),
      child: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.wifi_off_rounded, size: 56, color: cs.outline),
          const SizedBox(height: 16),
          const T("Can't open this page",
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(tr(tab.error ?? ''),
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant)),
          const SizedBox(height: 6),
          Text(tab.url,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.outline, fontSize: 12)),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: retry,
            icon: const Icon(Icons.refresh_rounded),
            label: const T('Try again'),
          ),
          const SizedBox(height: 10),
          Text(tr('Pull down to try again'),
              style: TextStyle(color: cs.outline, fontSize: 12)),
        ],
      ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shown over a tab while its very first page is starting to load.
class _OpeningCover extends StatefulWidget {
  final BrowserTab tab;
  const _OpeningCover({super.key, required this.tab});

  @override
  State<_OpeningCover> createState() => _OpeningCoverState();
}

class _OpeningCoverState extends State<_OpeningCover> {
  bool _slow = false;
  Timer? _t;
  Timer? _auto;
  Timer? _hide;
  bool _gone = false;

  void _reload() => widget.tab.controller
      ?.loadUrl(urlRequest: URLRequest(url: WebUri(widget.tab.url)));

  @override
  void initState() {
    super.initState();
    // nothing has come back after 6 s: the connection is probably stuck, so
    // start again once by itself (a fresh connection often answers at once)
    _auto = Timer(const Duration(seconds: 6), () {
      if (mounted && widget.tab.progress < 10) _reload();
    });
    // still nothing: say so and offer a try, instead of waiting silently
    _t = Timer(const Duration(seconds: 12), () {
      if (mounted) setState(() => _slow = true);
    });
    // the saved picture is only a stand-in: never keep it over a stuck page
    _hide = Timer(const Duration(seconds: 15), () {
      if (mounted) setState(() => _gone = true);
    });
  }

  @override
  void dispose() {
    _hide?.cancel();
    _t?.cancel();
    _auto?.cancel();
    super.dispose();
  }

  BrowserTab get tab => widget.tab;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fav = tab.favicon;
    if (_gone) return const IgnorePointer(child: SizedBox.shrink());
    final th = tab.thumb;
    if (th != null) {
      return Stack(children: [
        Positioned.fill(
          child: ColoredBox(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: Image.memory(th,
                fit: BoxFit.fitWidth,
                alignment: Alignment.topCenter,
                gaplessPlayback: true),
          ),
        ),
        const Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(minHeight: 3)),
      ]);
    }
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(18),
              ),
              child: fav != null && fav.isNotEmpty
                  ? Image.memory(fav, width: 36, height: 36)
                  : Text(
                      tab.host.isNotEmpty ? tab.host[0].toUpperCase() : '•',
                      style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          color: cs.primary)),
            ),
            const SizedBox(height: 16),
            Text(tab.host,
                style:
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 14),
            SizedBox(
              width: 120,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: const LinearProgressIndicator(minHeight: 4),
              ),
            ),
            if (_slow) ...[
              const SizedBox(height: 18),
              Text(tr('This site is slow to answer'),
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () {
                  setState(() => _slow = false);
                  _t?.cancel();
                  _t = Timer(const Duration(seconds: 12), () {
                    if (mounted) setState(() => _slow = true);
                  });
                  _reload();
                },
                icon: const Icon(Icons.refresh_rounded),
                label: const T('Try again'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Chrome-style plain wording for the usual load errors.
String friendlyPageError(String d) {
  final e = d.toUpperCase();
  if (e.contains('INTERNET_DISCONNECTED') || e.contains('NETWORK_CHANGED')) {
    return 'No internet connection';
  }
  if (e.contains('NAME_NOT_RESOLVED')) {
    return 'This website could not be found. Check the address.';
  }
  if (e.contains('TIMED_OUT')) return 'The website took too long to respond';
  if (e.contains('CONNECTION_REFUSED') ||
      e.contains('CONNECTION_RESET') ||
      e.contains('CONNECTION_CLOSED') ||
      e.contains('CONNECTION_FAILED')) {
    return 'The website could not be reached';
  }
  if (e.contains('SSL') || e.contains('CERT')) {
    return 'This connection is not secure';
  }
  return d.isEmpty ? 'The page could not be loaded' : d;
}
