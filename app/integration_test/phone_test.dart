// Runs on a real phone, emulator or simulator:
//   flutter test integration_test/phone_test.dart -d DEVICE
// Checks the parts that ordinary tests cannot reach.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vibeinstantchat/app_state.dart';
import 'package:vibeinstantchat/look.dart';
import 'package:vibeinstantchat/media.dart';
import 'package:vibeinstantchat/screens/camera.dart';
import 'package:vibeinstantchat/screens/viewer.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:path_provider/path_provider.dart';

Future<void> wait(WidgetTester t, bool Function() done, {int seconds = 20}) async {
  for (var i = 0; i < seconds * 10 && !done(); i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  expect(done(), isTrue);
}

Finder icon(String label) => find.byWidgetPredicate((w) => w is Icon && w.semanticLabel == label);

Future<List<String>> leftovers() async => [
      for (final d in {Directory.systemTemp, await getTemporaryDirectory()})
        if (d.existsSync())
          await for (final f in d.list(recursive: true).handleError((_) {}))
            if (RegExp(r'\.(jpe?g|heic|mp4|mov)$').hasMatch(f.path)) f.path
    ];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the vault survives in the real Keychain or Keystore', (t) async {
    final s = SecureStore();
    await s.deleteAll();
    final v = await Vault.create(s, '123456');
    v.data.look = 'Pink';
    await v.save();
    expect((await Vault.unlock(s, '123456')).data.look, 'Pink');
    await s.deleteAll();
    expect(await Vault.exists(s), isFalse);
  });

  testWidgets('saved chats survive a restart, and erasing leaves no files', (t) async {
    Future<AppState> open() async {
      final s = AppState(watchScreen: false);
      await s.load();
      return s;
    }

    final folder = Directory('${(await getApplicationSupportDirectory()).path}/chats');
    await SecureStore().deleteAll();
    var s = await open();
    await s.createPin('123456');
    await wait(t, () => s.chats != null);
    await s.addContact(PairResult(Uint8List(32)..[0] = 1, 0, '000000'), '🦊');
    expect(await s.sendText(s.chats!.list.single, 'see you'), isNull);
    s.lock();
    s = await open();
    await s.unlock('123456');
    await wait(t, () => s.chats != null);
    expect(s.chats!.list.single.last!.text, 'see you');
    final files = folder.listSync().whereType<File>().toList();
    expect(files, hasLength(1));
    expect(latin1.decode(files.single.readAsBytesSync()), isNot(contains('see you')));
    await s.eraseEverything();
    expect(folder.existsSync(), isFalse);
  });

  testWidgets('a healthy phone passes the checks', (t) async {
    final found = await const MethodChannel('vibeinstantchat/integrity').invokeListMethod<String>('check');
    expect(found, isEmpty);
  });

  testWidgets('libraries can be fingerprinted in memory', (t) async {
    if (!Platform.isIOS) return;
    final prints = (await const MethodChannel('vibeinstantchat/integrity').invokeMapMethod<String, String>('measure'))!;
    expect(prints, contains('Flutter'));
    // The workflow compares these with the files.
    prints.forEach((name, hash) => debugPrint('fingerprint $name=$hash'));
  });

  for (final (name, bytes, turns) in [('upright', _plain, 0), ('turned', _turned, 1)]) {
    testWidgets('an $name video plays from memory', (t) async {
      Duration? length;
      await t.pumpWidget(CupertinoApp(
          home: MediaView(MediaKind.video, base64.decode(bytes),
              onReady: (l) => length = l, onError: () => fail('did not play'))));
      await wait(t, () => length != null);
      expect(length!.inMilliseconds, closeTo(1500, 200));
      // Upright either way, whoever does the turning.
      final size = t.getSize(find.byType(RotatedBox));
      debugPrint('$name: $size, quarter turns ${t.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns}');
      expect(size.height > size.width, turns.isOdd);
      await t.pump(const Duration(seconds: 1));
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a broken video is refused, not a crash', (t) async {
    var failed = false;
    await t.pumpWidget(CupertinoApp(
        home: MediaView(MediaKind.video, Uint8List(5000), onReady: (_) {}, onError: () => failed = true)));
    await wait(t, () => failed);
  });

  testWidgets('videos and photos are checked, and unreadable ones refused', (t) async {
    // The code works on frames that are upright and in the right colours. Both
    // samples are red and blue: blue at the left, or at the bottom once turned.
    for (final (video, blue, red) in [(_plain, (40, 192), (250, 192)), (_turned, (192, 345), (192, 130))]) {
      final frames = (await mediaChannel.invokeListMethod<Uint8List>('frames', base64.decode(video)))!;
      expect(frames.length, greaterThanOrEqualTo(2));
      for (final f in frames) {
        expect(f.length, 384 * 384 * 4);
        List<int> at((int, int) p) => f.sublist((p.$2 * 384 + p.$1) * 4, (p.$2 * 384 + p.$1) * 4 + 3);
        final b = at(blue), r = at(red);
        expect(b[2], greaterThan(180), reason: 'blue is $b');
        expect(b[0], lessThan(80), reason: 'blue is $b');
        expect(r[0], greaterThan(180), reason: 'red is $r');
        expect(r[2], lessThan(80), reason: 'red is $r');
      }
      debugPrint('blue ${frames.map((f) => f.sublist((blue.$2 * 384 + blue.$1) * 4).take(3))}');
    }
    final watch = Stopwatch()..start();
    expect(await lookAt(MediaKind.video, base64.decode(_person)), Look.fine);
    debugPrint('checked a video in ${watch.elapsedMilliseconds} ms');
    expect(await lookAt(MediaKind.video, Uint8List(5000)), Look.failed);
    expect(await lookAt(MediaKind.photo, Uint8List(5000)), Look.failed);
  });

  testWidgets('photos are redrawn smaller', (t) async {
    final r = ui.PictureRecorder();
    Canvas(r).drawColor(const Color(0xFF3366FF), BlendMode.src);
    final img = await r.endRecording().toImage(2400, 1800);
    final png = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    final jpeg = (await mediaChannel.invokeMethod<Uint8List>('photo', png))!;
    expect(jpeg.take(2), [0xFF, 0xD8]);
    final small = await decodeImageFromList(jpeg);
    expect((small.width, small.height), (1600, 1200));
  });

  testWidgets('the camera takes a photo and a video and leaves no files', (t) async {
    final cameras = await availableCameras().catchError((_) => <CameraDescription>[]);
    if (cameras.isEmpty) return markTestSkipped('no camera here');
    for (final kind in MediaKind.values) {
      Captured? got;
      await t.pumpWidget(CupertinoApp(
          key: ValueKey(kind),
          home: Builder(
              builder: (c) => CupertinoButton(
                  onPressed: () async => got = await Navigator.of(c).push(
                      CupertinoPageRoute<Captured>(builder: (_) => const CameraScreen(video: true))),
                  child: const Text('open')))));
      await t.tap(find.text('open'));
      await wait(t, () => find.byType(CameraPreview).evaluate().isNotEmpty);
      if (kind == MediaKind.video) {
        await t.pump(const Duration(seconds: 1)); // The page is still sliding in.
        await t.tap(find.text('Video'));
        await t.pump(const Duration(milliseconds: 300));
        await wait(t, () => find.byType(CameraPreview).evaluate().isNotEmpty);
        await t.pump(const Duration(seconds: 1));
        await t.tap(find.bySemanticsLabel('Take'));
        await wait(t, () => find.bySemanticsLabel('Stop').evaluate().isNotEmpty);
        await t.pump(const Duration(seconds: 3));
        await t.tap(find.bySemanticsLabel('Stop'));
      } else {
        await t.pump(const Duration(seconds: 1));
        if (find.bySemanticsLabel('Zoom 1 times').evaluate().isNotEmpty) {
          await t.tap(find.bySemanticsLabel('Zoom 1 times'));
          await wait(t, () => find.bySemanticsLabel('Zoom 2 times').evaluate().isNotEmpty);
        }
        for (final next in ['Flash automatic', 'Flash on', 'Flash off']) {
          if (find.bySemanticsLabel(RegExp('^Flash')).evaluate().isEmpty) break;
          await t.tap(find.bySemanticsLabel(RegExp('^Flash')));
          await wait(t, () => find.bySemanticsLabel(next).evaluate().isNotEmpty);
        }
        await t.pump(const Duration(seconds: 1));
        await t.tap(find.bySemanticsLabel('Take'));
      }
      await wait(t, () => find.text('Send').evaluate().isNotEmpty);
      await wait(t, () => find.byType(kind == MediaKind.photo ? RawImage : Texture).evaluate().isNotEmpty);
      expect(await leftovers(), isEmpty);
      await wait(t, () => find.textContaining('Ready to send').evaluate().isNotEmpty);
      // Take it again.
      await t.tap(find.text('Retake'));
      await wait(t, () => find.byType(CameraPreview).evaluate().isNotEmpty);
      await t.pump(const Duration(seconds: 1));
      await t.tap(find.bySemanticsLabel('Take'));
      if (kind == MediaKind.video) {
        await wait(t, () => find.bySemanticsLabel('Stop').evaluate().isNotEmpty);
        await t.pump(const Duration(seconds: 2));
        await t.tap(find.bySemanticsLabel('Stop'));
      }
      await wait(t, () => find.text('Send').evaluate().isNotEmpty);
      await wait(t, () => find.byType(kind == MediaKind.photo ? RawImage : Texture).evaluate().isNotEmpty);
      await wait(t, () => find.textContaining('Ready to send').evaluate().isNotEmpty);
      await t.tap(find.text('Send'));
      await wait(t, () => got != null);
      debugPrint('${kind.name}: ${got!.bytes.length} bytes');
      expect(got!.kind, kind);
      expect(got!.bytes.length, inInclusiveRange(1000, maxMediaBytes(kind)));
      // The receiver of these bytes has to be able to wipe them.
      got!.bytes.fillRange(0, got!.bytes.length, 0);
    }
  });

  testWidgets('the home screen icon can change and change back', (t) async {
    const ch = MethodChannel('vibeinstantchat/icon');
    expect(await ch.invokeMethod<String>('get'), isNull);
    // On iPhones the change shows a message that a test cannot dismiss.
    if (!Platform.isAndroid) return;
    await ch.invokeMethod<void>('set', 'IconNeon');
    expect(await ch.invokeMethod<String>('get'), 'IconNeon');
    await ch.invokeMethod<void>('set');
    expect(await ch.invokeMethod<String>('get'), isNull);
  });
}

const _plain =
    'AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAAIZnJlZQAAD8ltZGF03gIATGF2YzYzLjI0LjEwMAACrJ8hhyHo/EXO'
    'klrlpLSWgprqVKn2++nTfnCDz6dJCCtakIK1VhCECohAVhCEFQgAgFYQhCtagKgOAAACfwYF//973EXpvebZSLeWLNgg2SPu73gy'
    'NjQgLSBjb3JlIDE2NSByMzIyMiBiMzU2MDVhIC0gSC4yNjQvTVBFRy00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMtMjAyNSAt'
    'IGh0dHA6Ly93d3cudmlkZW9sYW4ub3JnL3gyNjQuaHRtbCAtIG9wdGlvbnM6IGNhYmFjPTAgcmVmPTMgZGVibG9jaz0xOjA6MCBh'
    'bmFseXNlPTB4MToweDExMSBtZT1oZXggc3VibWU9NyBwc3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3JlZj0xIG1lX3Jhbmdl'
    'PTE2IGNocm9tYV9tZT0xIHRyZWxsaXM9MSA4eDhkY3Q9MCBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hyb21h'
    'X3FwX29mZnNldD0tMiB0aHJlYWRzPTMgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhyZWFkcz0wIG5yPTAgZGVjaW1hdGU9'
    'MSBpbnRlcmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0cmFpbmVkX2ludHJhPTAgYmZyYW1lcz0wIHdlaWdodHA9MCBrZXlp'
    'bnQ9MjUwIGtleWludF9taW49MTUgc2NlbmVjdXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjX2xvb2thaGVhZD00MCByYz1hYnIgbWJ0'
    'cmVlPTEgYml0cmF0ZT0zMCByYXRldG9sPTEuMCBxY29tcD0wLjYwIHFwbWluPTAgcXBtYXg9NjkgcXBzdGVwPTQgaXBfcmF0aW89'
    'MS40MCBhcT0xOjEuMDAAgAAAAFVliIQ/EYoAAiKxwABDejgACATJxEFQOJcQAA0B4gABcGiIKxccMdk5OTk5OTrrp6euuuuuuuun'
    'p666666666enrrrrrrrrp6euuuuuuuunp6666668AWiP3HAR4f4/nrWv/7H4/nzxrgCoigigigiQESyqAgICExBMEExwAT7vhxp3'
    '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'
    'AGRzdHNjAAAAAAAAAAcAAAABAAAAAQAAAAEAAAACAAAAAwAAAAEAAAAJAAAAAgAAAAEAAAAKAAAAAwAAAAEAAAARAAAAAgAAAAEA'
    'AAASAAAAAwAAAAEAAAAXAAAABAAAAAEAAAEcc3RzegAAAAAAAAAAAAAAQgAAAEsAAAAnAAAAMAAAAC8AAAAuAAAAMAAAAC0AAAAt'
    'AAAALgAAAC0AAAAtAAAALAAAAC4AAAAvAAAALQAAAC4AAAAuAAAALgAAACwAAAAxAAAALAAAAC0AAAAtAAAALQAAAC4AAAAuAAAA'
    'MAAAACsAAAAvAAAALQAAAC8AAAAvAAAAKwAAAC8AAAAuAAAALgAAAC8AAAAxAAAALQAAACwAAAAvAAAALQAAADIAAAAuAAAALgAA'
    'ADAAAAAtAAAALAAAAC8AAAAwAAAALgAAAC8AAAAvAAAALAAAAC8AAAAsAAAAMAAAAC0AAAAvAAAALwAAAC8AAAAvAAAALQAAADAA'
    'AAAsAAAAMAAAAGxzdGNvAAAAAAAAABcAAAAwAAADVwAAA+cAAAR8AAAFDgAABZ8AAAZDAAAG1QAAB3QAAAfYAAAIbgAACP8AAAmS'
    'AAAKJwAACr4AAAtQAAAL6AAADE8AAAzkAAANegAADgsAAA6hAAAPOAAAABpzZ3BkAQAAAHJvbGwAAAACAAAAAf//AAAAHHNiZ3AA'
    'AAAAcm9sbAAAAAEAAABCAAAAAQAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAA'
    'LWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjMuMTYuMTAw';

const _turned =
    'AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAAIZnJlZQAAD8ltZGF03gIATGF2YzYzLjI0LjEwMAACrJ8hhyHo/EXO'
    'klrlpLSWgprqVKn2++nTfnCDz6dJCCtakIK1VhCECohAVhCEFQgAgFYQhCtagKgOAAACfwYF//973EXpvebZSLeWLNgg2SPu73gy'
    'NjQgLSBjb3JlIDE2NSByMzIyMiBiMzU2MDVhIC0gSC4yNjQvTVBFRy00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMtMjAyNSAt'
    'IGh0dHA6Ly93d3cudmlkZW9sYW4ub3JnL3gyNjQuaHRtbCAtIG9wdGlvbnM6IGNhYmFjPTAgcmVmPTMgZGVibG9jaz0xOjA6MCBh'
    'bmFseXNlPTB4MToweDExMSBtZT1oZXggc3VibWU9NyBwc3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3JlZj0xIG1lX3Jhbmdl'
    'PTE2IGNocm9tYV9tZT0xIHRyZWxsaXM9MSA4eDhkY3Q9MCBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hyb21h'
    'X3FwX29mZnNldD0tMiB0aHJlYWRzPTMgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhyZWFkcz0wIG5yPTAgZGVjaW1hdGU9'
    'MSBpbnRlcmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0cmFpbmVkX2ludHJhPTAgYmZyYW1lcz0wIHdlaWdodHA9MCBrZXlp'
    'bnQ9MjUwIGtleWludF9taW49MTUgc2NlbmVjdXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjX2xvb2thaGVhZD00MCByYz1hYnIgbWJ0'
    'cmVlPTEgYml0cmF0ZT0zMCByYXRldG9sPTEuMCBxY29tcD0wLjYwIHFwbWluPTAgcXBtYXg9NjkgcXBzdGVwPTQgaXBfcmF0aW89'
    'MS40MCBhcT0xOjEuMDAAgAAAAFVliIQ/EYoAAiKxwABDejgACATJxEFQOJcQAA0B4gABcGiIKxccMdk5OTk5OTrrp6euuuuuuuun'
    'p666666666enrrrrrrrrp6euuuuuuuunp6666668AWiP3HAR4f4/nrWv/7H4/nzxrgCoigigigiQESyqAgICExBMEExwAT7vhxp3'
    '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'
    'AGRzdHNjAAAAAAAAAAcAAAABAAAAAQAAAAEAAAACAAAAAwAAAAEAAAAJAAAAAgAAAAEAAAAKAAAAAwAAAAEAAAARAAAAAgAAAAEA'
    'AAASAAAAAwAAAAEAAAAXAAAABAAAAAEAAAEcc3RzegAAAAAAAAAAAAAAQgAAAEsAAAAnAAAAMAAAAC8AAAAuAAAAMAAAAC0AAAAt'
    'AAAALgAAAC0AAAAtAAAALAAAAC4AAAAvAAAALQAAAC4AAAAuAAAALgAAACwAAAAxAAAALAAAAC0AAAAtAAAALQAAAC4AAAAuAAAA'
    'MAAAACsAAAAvAAAALQAAAC8AAAAvAAAAKwAAAC8AAAAuAAAALgAAAC8AAAAxAAAALQAAACwAAAAvAAAALQAAADIAAAAuAAAALgAA'
    'ADAAAAAtAAAALAAAAC8AAAAwAAAALgAAAC8AAAAvAAAALAAAAC8AAAAsAAAAMAAAAC0AAAAvAAAALwAAAC8AAAAvAAAALQAAADAA'
    'AAAsAAAAMAAAAGxzdGNvAAAAAAAAABcAAAAwAAADVwAAA+cAAAR8AAAFDgAABZ8AAAZDAAAG1QAAB3QAAAfYAAAIbgAACP8AAAmS'
    'AAAKJwAACr4AAAtQAAAL6AAADE8AAAzkAAANegAADgsAAA6hAAAPOAAAABpzZ3BkAQAAAHJvbGwAAAACAAAAAf//AAAAHHNiZ3AA'
    'AAAAcm9sbAAAAAEAAABCAAAAAQAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAA'
    'LWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjMuMTYuMTAw';

/// A portrait of the astronaut Eileen Collins. NASA, public domain.
const _person =
    'AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAOJbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAABkAAAQAAAQAA'
    'AAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAA'
    'ArN0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAABkAAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAA'
    'AAAAAAAAAAAAAABAAAAAAMAAAADAAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAZAAAAQAAABAAAAAAIrbWRpYQAAACBtZGhk'
    'AAAAAAAAAAAAAAAAAAAoAAAAQABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAAB1m1p'
    'bmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAZZzdGJsAAAAxnN0c2QA'
    'AAAAAAAAAQAAALZhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAMAAwABIAAAASAAAAAAAAAABFUxhdmM2My4yNC4xMDAgbGli'
    'eDI2NAAAAAAAAAAAAAAAGP//AAAAPGF2Y0MBZAAM/+EAHmdkAAyscgRDBmwFqAgQEgAAAwACAAADABQeKFMIwAEAB2joQ4ZLIsD9'
    '+PgAAAAAEHBhc3AAAAABAAAAAQAAABRidHJ0AAAAAAAAea4AAAAAAAAAGHN0dHMAAAAAAAAAAQAAAAgAAAgAAAAAFHN0c3MAAAAA'
    'AAAAAQAAAAEAAAA4Y3R0cwAAAAAAAAAFAAAAAQAAEAAAAAABAABAAAAAAAEAABgAAAAAAgAAAAAAAAADAAAIAAAAABxzdHNjAAAA'
    'AAAAAAEAAAABAAAACAAAAAEAAAA0c3RzegAAAAAAAAAAAAAACAAAF+IAAAAQAAAAEQAAABEAAAARAAAAEAAAABAAAAARAAAAFHN0'
    'Y28AAAAAAAAAAQAAA7kAAABidWR0YQAAAFptZXRhAAAAAAAAACFoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAAC1pbHN0'
    'AAAAJal0b28AAAAdZGF0YQAAAAEAAAAATGF2ZjYzLjE2LjEwMAAAAAhmcmVlAAAYXm1kYXQAAAKvBgX//6vcRem95tlIt5Ys2CDZ'
    'I+7veDI2NCAtIGNvcmUgMTY1IHIzMjIyIGIzNTYwNWEgLSBILjI2NC9NUEVHLTQgQVZDIGNvZGVjIC0gQ29weWxlZnQgMjAwMy0y'
    'MDI1IC0gaHR0cDovL3d3dy52aWRlb2xhbi5vcmcveDI2NC5odG1sIC0gb3B0aW9uczogY2FiYWM9MSByZWY9MTYgZGVibG9jaz0x'
    'OjA6MCBhbmFseXNlPTB4MzoweDEzMyBtZT11bWggc3VibWU9MTAgcHN5PTEgcHN5X3JkPTEuMDA6MC4wMCBtaXhlZF9yZWY9MSBt'
    'ZV9yYW5nZT0yNCBjaHJvbWFfbWU9MSB0cmVsbGlzPTIgOHg4ZGN0PTEgY3FtPTAgZGVhZHpvbmU9MjEsMTEgZmFzdF9wc2tpcD0x'
    'IGNocm9tYV9xcF9vZmZzZXQ9LTIgdGhyZWFkcz02IGxvb2thaGVhZF90aHJlYWRzPTEgc2xpY2VkX3RocmVhZHM9MCBucj0wIGRl'
    'Y2ltYXRlPTEgaW50ZXJsYWNlZD0wIGJsdXJheV9jb21wYXQ9MCBjb25zdHJhaW5lZF9pbnRyYT0wIGJmcmFtZXM9OCBiX3B5cmFt'
    'aWQ9MiBiX2FkYXB0PTIgYl9iaWFzPTAgZGlyZWN0PTMgd2VpZ2h0Yj0xIG9wZW5fZ29wPTAgd2VpZ2h0cD0yIGtleWludD0yNTAg'
    'a2V5aW50X21pbj01IHNjZW5lY3V0PTQwIGludHJhX3JlZnJlc2g9MCByY19sb29rYWhlYWQ9NjAgcmM9Y3JmIG1idHJlZT0xIGNy'
    'Zj0zMi4wIHFjb21wPTAuNjAgcXBtaW49MCBxcG1heD02OSBxcHN0ZXA9NCBpcF9yYXRpbz0xLjQwIGFxPTE6MS4wMACAAAAVK2WI'
    'gQA/z3hA/C60mXs7ITcPtC705PTK/5e/ZsBkdnJGad+gC3gdIGb5WSG0pNU/nwu1N9AscKrSfv6oS12JBW9XtQ3m6oqSh0K9Mo1J'
    'nhUTRSZrCe3zfyRL3TRM97CImPQq1UeU7izMQ+4VvI7zRB4ECuioEKXc8brTCPWTX2eZdx5UAP8qPGlj53aJeaOydtLULxSHSFMj'
    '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';
