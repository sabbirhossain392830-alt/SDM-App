import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../l10n.dart';
import 'browser_controller.dart';
import 'browser_tab.dart';

/// What Chrome shows when the lock beside the address is tapped.
Future<void> showSiteInfo(
    BuildContext context, BrowserController b, BrowserTab t) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => _SiteInfo(browser: b, tab: t),
  );
}

class _SiteInfo extends StatelessWidget {
  final BrowserController browser;
  final BrowserTab tab;
  const _SiteInfo({required this.browser, required this.tab});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: browser,
      builder: (context, _) {
        final secure = tab.isSecure;
        final http = tab.isHttp;
        final host = tab.host;
        final blocking = browser.blockAds && !browser.adsAllowedFor(host);
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Row(children: [
                  Icon(
                      secure
                          ? Icons.lock_rounded
                          : (http
                              ? Icons.lock_open_rounded
                              : Icons.info_outline_rounded),
                      color: secure
                          ? const Color(0xFF16A34A)
                          : (http ? const Color(0xFFF59E0B) : cs.outline)),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(host,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 18, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 2),
                          T(
                              secure
                                  ? 'Connection is secure'
                                  : (http
                                      ? 'Connection is not secure'
                                      : 'Site information'),
                              style: TextStyle(color: cs.onSurfaceVariant)),
                        ]),
                  ),
                ]),
              ),
              if (http)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: T(
                      'Do not enter passwords or card numbers on this site.',
                      style: TextStyle(color: cs.error, fontSize: 13)),
                ),
              const Divider(height: 1),
              SwitchListTile(
                secondary: const Icon(Icons.shield_outlined),
                title: const T('Block ads on this site'),
                subtitle: browser.blockAds
                    ? null
                    : const T('Ad block is off for every site (Menu)'),
                value: blocking,
                onChanged: browser.blockAds
                    ? (v) => browser.setAdsAllowed(tab, !v)
                    : null,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.desktop_windows_outlined),
                title: const T('Desktop Mode'),
                value: browser.desktopMode,
                onChanged: (v) => browser.setDesktopMode(v),
              ),
              ListTile(
                leading: const Icon(Icons.cookie_outlined),
                title: const T('Clear cookies for this site'),
                onTap: () async {
                  final url = WebUri('https://$host/');
                  try {
                    final cm = CookieManager.instance();
                    final list = await cm.getCookies(url: url);
                    for (final c in list) {
                      await cm.deleteCookie(
                          url: url,
                          name: c.name,
                          domain: c.domain,
                          path: c.path ?? '/');
                    }
                  } catch (_) {}
                  if (context.mounted) {
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        behavior: SnackBarBehavior.floating,
                        duration: const Duration(seconds: 2),
                        content: Text(tr('Cookies cleared'))));
                  }
                },
              ),
              const SizedBox(height: 8),
            ]),
          ),
        );
      },
    );
  }
}
