import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibeinstantchat/look.dart';
import 'package:vibeinstantchat/screens/viewer.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart' show wipe;

/// A stand-in for an everyday photo.
Future<Uint8List> plain(int w, int h) async {
  final r = ui.PictureRecorder();
  Canvas(r)
    ..drawColor(const Color(0xFF88AACC), BlendMode.src)
    ..drawRect(Rect.fromLTWH(0, h * .7, w * 1.0, h * .3), Paint()..color = const Color(0xFF557733));
  final img = await r.endRecording().toImage(w, h);
  return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

void main() {
  // Manet's Olympia, 1863, public domain: a nude that is safe to keep here.
  Uint8List nude() => File('test/painting.jpg').readAsBytesSync();

  // The model is less sure of paintings than of photos.
  setUp(() => lookLimit = .5);
  tearDown(() => lookLimit = .9);

  testWidgets('nudity is blocked and other photos are not', (t) async {
    await t.runAsync(() async {
      expect(await lookAt(MediaKind.photo, nude()), Look.blocked);
      for (final (w, h) in [(400, 400), (600, 800), (800, 450)]) {
        expect(await lookAt(MediaKind.photo, await plain(w, h)), Look.fine);
      }
    });
  });

  testWidgets('a black picture is not mistaken for something', (t) async {
    await t.runAsync(() async {
      final r = ui.PictureRecorder();
      Canvas(r).drawColor(const Color(0xFF000000), BlendMode.src);
      final img = await r.endRecording().toImage(300, 400);
      final png = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      expect(await lookAt(MediaKind.photo, png), Look.fine);
    });
  });

  testWidgets('whatever cannot be checked is refused', (t) async {
    await t.runAsync(() async {
      expect(await lookAt(MediaKind.photo, Uint8List(100)), Look.failed);
      expect(await lookAt(MediaKind.photo, await plain(1200, 100)), Look.failed);
      // No phone here to read videos.
      expect(await lookAt(MediaKind.video, Uint8List(100)), Look.failed);
    });
  });

  testWidgets('the squares along a photo cover all of it', (t) async {
    await t.runAsync(() async {
      expect(await photoPictures(await plain(500, 500)), hasLength(1));
      expect(await photoPictures(await plain(600, 800)), hasLength(3));
      final p = await photoPictures(await plain(400, 800));
      expect(p, hasLength(3));
      // Sky at the top left of the first, grass at the bottom right of the last.
      expect(p[1].sublist(0, 3), [0x88, 0xAA, 0xCC]);
      expect(p[2].sublist(p[2].length - 4, p[2].length - 1), [0x55, 0x77, 0x33]);
    });
  });

  testWidgets('a blocked photo is wiped and never shown', (t) async {
    final bytes = nude();
    await t.pumpWidget(CupertinoApp(home: MediaScreen(MediaKind.photo, bytes, onRefused: () => wipe(bytes))));
    expect(find.byType(MediaView), findsNothing);
    for (var i = 0; i < 300 && find.text('Photo Blocked').evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
      expect(find.byType(MediaView), findsNothing);
    }
    expect(find.text('Photo Blocked'), findsOneWidget);
    expect(bytes.every((b) => b == 0), isTrue);
    await t.pumpWidget(const SizedBox());
  });
}
