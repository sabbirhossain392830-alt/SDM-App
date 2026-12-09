import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n.dart';

/// Links such as tel:, mailto:, whatsapp: or market: belong to other apps.
/// After a tap, asks once and hands the link over (like Chrome does).
/// Returns a web address to load in the tab when the link had a fallback.
Future<String?> openInOtherApp(BuildContext context, String url) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.open_in_new_rounded),
      title: const T('Open this link in another app?'),
      content: Text(
        url.length > 140 ? '${url.substring(0, 140)}…' : url,
        style: TextStyle(
            fontSize: 13, color: Theme.of(ctx).colorScheme.onSurfaceVariant),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const T('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const T('Open')),
      ],
    ),
  );
  if (ok != true) return null;
  String r = 'error';
  try {
    r = await const MethodChannel('drom/app')
            .invokeMethod<String>('openUrl', {'url': url}) ??
        'error';
  } catch (_) {}
  if (r.startsWith('fallback:')) return r.substring(9);
  if (r != 'ok' && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(tr('No app found to open this link'))));
  }
  return null;
}
