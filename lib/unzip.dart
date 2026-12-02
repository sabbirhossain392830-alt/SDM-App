import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n.dart';
import 'link_intake.dart' show rootNavigatorKey;
import 'open_file.dart' show openExternal;

/// What to do with a downloaded zip: unzip it here, or open it elsewhere.
Future<void> zipActions(String path) async {
  final ctx = rootNavigatorKey.currentContext;
  if (ctx == null) return openExternal(path);
  final name = path.split('/').last;
  final pick = await showModalBottomSheet<String>(
    context: ctx,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text(name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        ),
        ListTile(
          leading: const Icon(Icons.folder_zip_rounded),
          title: const T('Extract here'),
          subtitle: const T('Unzip into a new folder next to the file'),
          onTap: () => Navigator.pop(c, 'x'),
        ),
        ListTile(
          leading: const Icon(Icons.open_in_new_rounded),
          title: const T('Open with another app'),
          onTap: () => Navigator.pop(c, 'o'),
        ),
        const SizedBox(height: 8),
      ]),
    ),
  );
  if (pick == 'x') {
    await extractZip(path);
  } else if (pick == 'o') {
    await openExternal(path);
  }
}

String _outFolder(String zipPath) {
  final cut = zipPath.lastIndexOf('/');
  final dir = zipPath.substring(0, cut);
  var base = zipPath.substring(cut + 1);
  final dot = base.lastIndexOf('.');
  if (dot > 0) base = base.substring(0, dot);
  var out = '$dir/$base';
  var n = 1;
  while (Directory(out).existsSync()) {
    out = '$dir/$base ($n)';
    n++;
  }
  return out;
}

/// Runs in a background isolate. Returns the number of files written.
int _unzipJob(List<String> a) {
  final zip = a[0], out = a[1];
  final pw = a[2].isEmpty ? null : a[2];
  try {
    extractFileToDisk(zip, out, password: pw);
  } catch (e) {
    try {
      Directory(out).deleteSync(recursive: true);
    } catch (_) {}
    rethrow;
  }
  var n = 0;
  for (final e in Directory(out).listSync(recursive: true)) {
    if (e is File) n++;
  }
  return n;
}

Future<void> extractZip(String path, {String password = ''}) async {
  final ctx = rootNavigatorKey.currentContext;
  if (ctx == null) return;
  final out = _outFolder(path);
  showDialog<void>(
    context: ctx,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(children: [
          const SizedBox(
              width: 26,
              height: 26,
              child: CircularProgressIndicator(strokeWidth: 3)),
          const SizedBox(width: 18),
          const Expanded(child: T('Extracting…')),
        ]),
      ),
    ),
  );
  int? count;
  Object? err;
  try {
    final low = path.toLowerCase();
    if (low.endsWith('.7z') || low.endsWith('.rar')) {
      count = await const MethodChannel('drom/archive').invokeMethod<int>(
          'extract', {'path': path, 'out': out, 'password': password});
    } else {
      count = await compute(_unzipJob, [path, out, password]);
    }
  } catch (e) {
    err = e;
  }
  final c2 = rootNavigatorKey.currentContext;
  if (c2 == null) return;
  Navigator.of(c2, rootNavigator: true).pop(); // progress dialog
  if (!c2.mounted) return;
  if (err == null) {
    await showDialog<void>(
      context: c2,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.check_circle_rounded, color: Colors.green),
        title: const T('Extracted'),
        content: Text('$count ${tr('files')}\n\n$out'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const T('OK')),
        ],
      ),
    );
    return;
  }
  // wrong / missing password, or a damaged zip: offer a password retry
  final field = TextEditingController();
  final retry = await showDialog<bool>(
    context: c2,
    builder: (c) => AlertDialog(
      icon: const Icon(Icons.lock_outline_rounded),
      title: const T('Could not extract'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const T('The file may be damaged or protected by a password.'),
        const SizedBox(height: 14),
        TextField(
          controller: field,
          obscureText: true,
          decoration: InputDecoration(hintText: tr('Password')),
        ),
      ]),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const T('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const T('Try again')),
      ],
    ),
  );
  if (retry == true && field.text.isNotEmpty) {
    await extractZip(path, password: field.text);
  }
}
