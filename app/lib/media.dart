import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// The most pixels along one side of a photo.
const maxPhotoSide = 4096;

const mediaChannel = MethodChannel('vibeinstantchat/media');

/// The phone's camera can only record into a file. It is read into memory and
/// deleted straight away.
Future<Uint8List> takeFile(String path) async {
  final f = File(path);
  try {
    return await f.readAsBytes();
  } finally {
    if (f.existsSync()) await f.delete();
  }
}

/// Removes recordings that were cut short, for example by a crash.
Future<void> sweepCamera() async {
  if (!Platform.isIOS && !Platform.isAndroid) return;
  final folders = {
    Directory.systemTemp.path,
    (await getTemporaryDirectory()).path,
  };
  for (final path in folders) {
    final d = Directory(path);
    if (!d.existsSync()) continue;
    await for (final f in d.list(recursive: true, followLinks: false).handleError((_) {})) {
      if (f is File && RegExp(r'\.(jpe?g|heic|mp4|mov)$', caseSensitive: false).hasMatch(f.path)) {
        try {
          await f.delete();
        } on FileSystemException {
          // Already gone.
        }
      }
    }
  }
}
