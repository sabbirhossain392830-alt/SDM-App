import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'download_manager.dart';
import 'l10n.dart';
import 'link_intake.dart' show rootNavigatorKey;

bool isVideoFile(String path) {
  final d = path.lastIndexOf('.');
  if (d < 0) return false;
  return const {'mp4', 'm4v', 'mkv', 'webm', 'avi', 'mov', '3gp', 'ts', 'flv'}
      .contains(path.substring(d + 1).toLowerCase());
}

/// Saves the sound of a video as its own audio file next to it (no quality
/// loss, quick). The format follows the sound inside: AAC -> .m4a,
/// MP3 -> .mp3, Opus -> .ogg.
Future<void> extractAudio(String videoPath) async {
  final ctx = rootNavigatorKey.currentContext;
  if (ctx == null) return;
  final cut = videoPath.lastIndexOf('/');
  final dir = videoPath.substring(0, cut);
  var base = videoPath.substring(cut + 1);
  final dot = base.lastIndexOf('.');
  if (dot > 0) base = base.substring(0, dot);
  var out = '$dir/$base';
  var n = 1;
  bool taken(String o) =>
      File('$o.m4a').existsSync() ||
      File('$o.mp3').existsSync() ||
      File('$o.ogg').existsSync();
  while (taken(out)) {
    out = '$dir/$base ($n)';
    n++;
  }
  showDialog<void>(
    context: ctx,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: Center(
        child: Material(
          borderRadius: BorderRadius.circular(24),
          color: Theme.of(ctx).colorScheme.surfaceContainerHigh,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              T('Extracting audio',
                  style: const TextStyle(fontSize: 16)),
            ]),
          ),
        ),
      ),
    ),
  );
  String? res;
  String? err;
  try {
    res = await const MethodChannel('drom/archive')
        .invokeMethod<String>('audio', {'path': videoPath, 'out': out});
  } on PlatformException catch (e) {
    err = e.code;
  } catch (_) {
    err = 'error';
  }
  final c2 = rootNavigatorKey.currentContext;
  if (c2 == null) return;
  Navigator.of(c2, rootNavigator: true).pop();
  String msg;
  if (res != null) {
    await DownloadManager.instance.addExtracted(videoPath, [res]);
    msg = '${tr('Audio saved')}: ${res.split('/').last}';
  } else if (err == 'noaudio') {
    msg = tr('This video has no sound');
  } else if (err == 'unsupported') {
    msg = tr('This sound format cannot be saved on its own');
  } else {
    msg = tr('Could not extract the audio');
  }
  if (!c2.mounted) return;
  ScaffoldMessenger.of(c2).showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating, content: Text(msg)));
}
