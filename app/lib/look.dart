import 'dart:isolate';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'media.dart';

enum Look {
  fine,

  /// Seems to show nudity or sexual content.
  blocked,

  /// Could not be checked, so it is not shown or sent either.
  failed,
}

/// Raise it for fewer false alarms, lower it to miss less. Of 344 everyday
/// photos it blocks 1, or 0 to 3 when they are made dim, warm, blurry or
/// close-up. At .5 that was 2, or 3 to 12. By its maker's chart it finds about
/// 91 in 100, and 97 at .5. Above .93 it finds almost nothing.
/// Only tests change it.
@visibleForTesting
double lookLimit = .9;

/// BLAKE2b-256 of assets/look.bin, printed by tools/look_model.py.
const _weights = '2f7f88c67c135cc4b7f77c1cb6733c8650cfc19ab01c129841f833e9343f3d1c';

Future<bool>? _ready;

Future<bool> _load() async {
  try {
    final d = await rootBundle.load('assets/look.bin');
    final bytes = d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes);
    final hash = blake2b(bytes).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return hash == _weights && loadLook(bytes);
  } on Object {
    return false;
  } finally {
    rootBundle.evict('assets/look.bin');
  }
}

/// Loads the picture check ahead of time.
Future<bool> prepareLook() => _ready ??= _load();

/// Checks a photo or video for nudity and sexual content, on this phone only.
/// Nothing is reported or stored. The sender's phone asks before sending and
/// the receiver's before showing, in case the sender's app was tampered with.
Future<Look> lookAt(MediaKind kind, Uint8List bytes) async {
  var pictures = const <Uint8List>[];
  try {
    if (!await prepareLook()) return Look.failed;
    pictures = kind == MediaKind.photo
        ? await photoPictures(bytes)
        : (await mediaChannel.invokeListMethod<Uint8List>('frames', bytes))!;
    if (pictures.isEmpty) return Look.failed;
    // A few at a time, which phones have the processors for.
    final scores = (await Future.wait([
      for (var i = 0; i < 3 && i < pictures.length; i++)
        _scores([for (var j = i; j < pictures.length; j += 3) pictures[j]]),
    ]))
        .expand((s) => s);
    if (scores.any((s) => s < 0)) return Look.failed;
    return scores.reduce(max) >= lookLimit ? Look.blocked : Look.fine;
  } on Object {
    return Look.failed;
  } finally {
    // Those that came from a channel are read-only.
    if (kind == MediaKind.photo) pictures.forEach(wipe);
  }
}

/// Apart, so that the isolate is sent these pictures and nothing else.
Future<List<double>> _scores(List<Uint8List> pictures) => Isolate.run(() => pictures.map(look).toList());

/// The whole photo squeezed into a square, then squares along its longer side
/// so that nothing small at the edge is missed.
@visibleForTesting
Future<List<Uint8List>> photoPictures(Uint8List bytes) async {
  const side = lookSide;
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final d = await ui.ImageDescriptor.encoded(buffer);
  try {
    final w = d.width, h = d.height, long = max(w, h) / min(w, h);
    // A camera does not make these. The viewer refuses the large ones too.
    if (max(w, h) > maxPhotoSide || long > 3) throw const FormatException();
    Future<Uint8List> pixels(int width, int height) async {
      final codec = await d.instantiateCodec(targetWidth: width, targetHeight: height);
      final image = (await codec.getNextFrame()).image;
      final data = await image.toByteData();
      image.dispose();
      codec.dispose();
      return data!.buffer.asUint8List();
    }

    final out = [await pixels(side, side)];
    if (long < 1.1) return out;
    final tall = h > w, length = (side * long).round();
    final all = await pixels(tall ? side : length, tall ? length : side);
    final count = long.ceil();
    for (var i = 0; i < count; i++) {
      final from = (length - side) * i ~/ (count - 1);
      final part = Uint8List(side * side * 4);
      if (tall) {
        part.setRange(0, part.length, all, from * side * 4);
      } else {
        for (var y = 0; y < side; y++) {
          part.setRange(y * side * 4, (y + 1) * side * 4, all, (y * length + from) * 4);
        }
      }
      out.add(part);
    }
    wipe(all);
    return out;
  } finally {
    d.dispose();
    buffer.dispose();
  }
}
