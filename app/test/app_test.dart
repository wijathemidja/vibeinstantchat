import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibeinstantchat/age.dart';
import 'package:vibeinstantchat/app_state.dart';
import 'package:vibeinstantchat/legal.dart';
import 'package:vibeinstantchat/look.dart';
import 'package:vibeinstantchat/main.dart';
import 'package:vibeinstantchat/screens/plus.dart';
import 'package:vibeinstantchat/screens/viewer.dart';
import 'package:vibeinstantchat/store.dart';
import 'package:vibeinstantchat/theme.dart' show tint;
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

/// Set VIBEINSTANTCHAT_SHOTS to a folder to save screenshots while testing.
final shots = Platform.environment['VIBEINSTANTCHAT_SHOTS'];

Future<void> loadFonts() async {
  final dir = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  for (final (family, file) in [
    ('CupertinoSystemText', 'Roboto-Regular.ttf'),
    ('CupertinoSystemDisplay', 'Roboto-Regular.ttf'),
  ]) {
    final f = File('$dir/$file');
    if (!f.existsSync()) continue;
    final bytes = ByteData.sublistView(f.readAsBytesSync());
    await (FontLoader(family)..addFont(Future.value(bytes))).load();
  }
  await (FontLoader('packages/cupertino_icons/CupertinoIcons')
        ..addFont(rootBundle.load('packages/cupertino_icons/assets/CupertinoIcons.ttf')))
      .load();
}

Finder icon(String label) =>
    find.byWidgetPredicate((w) => w is Icon && w.semanticLabel == label);

void main() {
  late AppState state;

  Future<void> shot(WidgetTester t, String name) async {
    if (shots == null) return;
    await t.runAsync(() async {
      final b = t.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
      final img = await b.toImage(pixelRatio: 2);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      File('$shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  /// Lets real isolates finish while moving fake timers forward.
  Future<void> settle(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue);
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> enter(WidgetTester t, String pin) async {
    for (final d in pin.split('')) {
      await t.tap(find.text(d).last);
      await t.pump();
    }
    await t.tap(find.text('Continue'));
    await t.pump();
  }

  Future<void> start(WidgetTester t) async {
    if (shots != null) await t.runAsync(loadFonts);
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    state = AppState(store: MemoryStore(), argonKiB: 64, watchScreen: false);
    await t.runAsync(state.load);
    await t.pumpWidget(RepaintBoundary(key: const Key('shot'), child: VibevibeinstantchatApp(state)));
    await t.pump();
  }

  Future<void> agree(WidgetTester t) async {
    await shot(t, '0-rules');
    expect(find.text('Continue'), findsNothing);
    await t.tap(find.text('Agree and Continue'));
    await t.pump();
  }

  Future<void> setUpPin(WidgetTester t, {bool tutorial = false}) async {
    await agree(t);
    await enter(t, '123456');
    await enter(t, '123456');
    await settle(t, () => state.gate == Gate.open);
    if (tutorial) return;
    await t.tap(find.text('Skip'));
    await t.pump();
  }

  Future<void> finish(WidgetTester t) async {
    state.lock();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 30));
  }

  testWidgets('set a PIN, practise a conversation, end', (t) async {
    await start(t);
    await shot(t, '1-setup');
    await setUpPin(t, tutorial: true);
    await shot(t, '2-tutorial');
    expect(state.data.newcomer, isTrue);
    await t.tap(find.text('Try a Conversation'));
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Calling…'), findsOneWidget);
    await shot(t, '3-calling');
    await settle(t, () => state.active!.state == CallState.live);
    await t.enterText(find.byType(CupertinoTextField), 'hello there');
    await t.tap(icon('Send'));
    await settle(t, () => state.active!.conversation!.messages.length >= 3);
    expect(find.text('hello there'), findsOneWidget);
    await shot(t, '4-chat');
    await t.tap(find.text('End'));
    await t.pump(const Duration(milliseconds: 500));
    // Practice is gone from home, and stays gone, but is in Settings.
    expect(icon('Add'), findsOneWidget);
    expect(find.text('Nobody Here Yet'), findsOneWidget);
    expect(find.byKey(const ValueKey(practiceId)), findsNothing);
    await shot(t, '2b-home');
    state.lock();
    await t.pump();
    await enter(t, '123456');
    await settle(t, () => state.gate == Gate.open);
    expect(find.text('Nobody Here Yet'), findsOneWidget);
    await t.tap(icon('Settings'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('Tutorial'), 200);
    await t.tap(find.text('Tutorial'));
    await t.pumpAndSettle();
    expect(find.text('Skip'), findsNothing);
    await t.tap(find.text('Try a Conversation'));
    await t.pump(const Duration(milliseconds: 500));
    await settle(t, () => state.active!.state == CallState.live);
    await finish(t);
  });

  testWidgets('the agreements open before agreeing and match the docs', (t) async {
    await start(t);
    for (final (name, text, file) in [
      ('Terms of Service', terms, 'TERMS'),
      ('Privacy Policy', privacy, 'PRIVACY'),
    ]) {
      expect(File('../docs/$file.md').readAsStringSync(), '# $name\n\n$text');
      await t.tap(find.text(name));
      await t.pumpAndSettle();
      expect(find.textContaining('Last updated'), findsOneWidget);
      expect(find.textContaining('**', findRichText: true), findsNothing);
      await shot(t, '13-$file');
      await t.scrollUntilVisible(find.text('Copy Address'), 600,
          scrollable: find.byType(Scrollable).last);
      await t.tap(find.byType(CupertinoNavigationBarBackButton));
      await t.pumpAndSettle();
    }
    await finish(t);
  });

  testWidgets('settings and pairing open from home', (t) async {
    await start(t);
    await setUpPin(t);
    await t.runAsync(() async {
      for (final a in ['🦊', '🐳', '🌵']) {
        await state.addContact(PairResult(randomBytes(32), 0, '000000'), a);
      }
    });
    await t.pump();
    await shot(t, '6-people');
    await t.tap(icon('Settings'));
    await t.pumpAndSettle();
    expect(find.text('Duress PIN'), findsOneWidget);
    // Notifications need iOS, so the switch is hidden elsewhere.
    expect(find.text('Notifications'), findsNothing);
    CupertinoSwitch ultra() => t.widget(find.byType(CupertinoSwitch));
    // Only offered when the relay has an onion address.
    expect(ultra().onChanged, isNull);
    await t.runAsync(() => state.setRelay('ws://${'a' * 56}.onion/s1#${'K' * 43}'));
    await t.pump();
    expect(state.status, 'This relay needs Ultra Secure');
    expect(ultra().onChanged, isNotNull);
    await t.runAsync(() => state.setUltra(true));
    await t.pump();
    expect(state.status, 'Connecting through Tor…');
    await t.runAsync(() => state.setRelay('192.168.1.20'));
    expect(state.online, isFalse);
    expect(state.status, 'This relay does not support Ultra Secure');
    await t.runAsync(() => state.setRelay(null));
    await t.runAsync(() => state.setUltra(false));
    await t.pump();
    await shot(t, '7-settings');
    await t.tap(find.byType(CupertinoNavigationBarBackButton));
    await t.pumpAndSettle();
    await t.tap(icon('Add'));
    await t.pumpAndSettle();
    await t.tap(find.text('Add Someone Nearby'));
    await t.pumpAndSettle();
    expect(find.text('Show'), findsOneWidget);
    await shot(t, '8-pair');
    await finish(t);
  });

  testWidgets('dark mode and a small phone lay out without overflow', (t) async {
    await start(t);
    t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
    t.view.physicalSize = const Size(320, 568);
    await t.pump();
    await agree(t);
    await t.ensureVisible(find.text('Continue'));
    for (final d in '123456'.split('')) {
      await t.tap(find.text(d).last);
      await t.pump();
    }
    t.view.physicalSize = const Size(390, 844);
    await t.pump();
    await shot(t, '9-dark-lock');
    await finish(t);
  });

  testWidgets('group: invite two people and talk', (t) async {
    await start(t);
    await setUpPin(t);
    final a = randomBytes(32), b = randomBytes(32);
    final hub = LoopbackHub();
    await t.runAsync(() async {
      await state.addContact(PairResult(a, 0, '000000'), '🦊');
      await state.addContact(PairResult(b, 0, '000000'), '🐳');
      state.connectTo(hub.connect());
    });
    final guests = [
      for (final s in [a, b]) Messenger(hub.connect())..setContacts({'h': PairKeys(s, 1)})
    ];
    await t.pump(const Duration(milliseconds: 100));
    await t.tap(icon('Add'));
    await t.pumpAndSettle();
    await t.tap(find.text('New Group'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey(state.contacts[0].id)));
    await t.tap(find.byKey(ValueKey(state.contacts[1].id)));
    await t.pump();
    await shot(t, '10-group-pick');
    await t.tap(find.text('Start'));
    await t.pump(const Duration(milliseconds: 500));
    await shot(t, '12-group-calling');
    guests[0].accept();
    await settle(t, () => state.active!.state == CallState.live);
    expect(find.text('Waiting for 1 more'), findsOneWidget);
    guests[1].accept();
    await settle(t, () => state.active!.conversation!.others.length == 2);
    guests[0].conversation!.sendText('Is everyone here?');
    guests[1].conversation!.sendText('I am. Where are we meeting?');
    expect(state.sendText('By the river, at nine'), isNull);
    // Never in groups, not even for people it is allowed with.
    for (final p in state.contacts) {
      p.nudity = true;
    }
    expect(state.allowsNudity(state.active!.conversation!), isFalse);
    expect(state.askAboutNudity(state.active!.conversation!), isNull);
    for (final m in [...guests, state.active!]) {
      await settle(t, () => m.conversation!.messages.length == 3);
    }
    // Neither guest has met the other, so the host's phone passed this on.
    expect(guests[1].conversation!.messages.map((m) => m.text), contains('Is everyone here?'));
    expect(guests[1].conversation!.others, [0, 1]);
    expect(find.text('Is everyone here?'), findsOneWidget);
    await shot(t, '11-group-chat');
    guests[0].hangUp();
    await settle(t, () => find.text('left').evaluate().isNotEmpty);
    for (final g in guests) {
      unawaited(g.dispose());
    }
    await finish(t);
  });

  testWidgets('leaving the app locks it and ends the conversation', (t) async {
    await start(t);
    await setUpPin(t);
    state.call(practiceId);
    await settle(t, () => state.active!.state == CallState.live);
    final c = state.active!.conversation!..sendText('secret');
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pump();
    expect(c.ended, isTrue);
    expect(c.messages, isEmpty);
    expect(state.gate, Gate.locked);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pump();
    expect(find.text('Enter your PIN'), findsOneWidget);
    await finish(t);
  });

  testWidgets('duress PIN opens an ordinary empty app', (t) async {
    await start(t);
    await setUpPin(t);
    await t.runAsync(() async {
      await state.addContact(PairResult(randomBytes(32), 0, '000000'), '🦊');
      expect(await state.setDuressPin('999999'), isTrue);
    });
    state.lock();
    await t.pump();
    await enter(t, '000000');
    await settle(t, () => find.text('Wrong PIN').evaluate().isNotEmpty);
    await enter(t, '999999');
    await settle(t, () => state.gate == Gate.open);
    expect(find.text('Skip'), findsNothing, reason: 'a welcome would show that everything was erased');
    expect(find.text('Nobody Here Yet'), findsOneWidget);
    expect(state.contacts, isEmpty);
    expect(icon('Add'), findsOneWidget);
    await finish(t);
  });

  testWidgets('a password can replace the PIN', (t) async {
    await start(t);
    await setUpPin(t);
    await t.tap(icon('Settings'));
    await t.pumpAndSettle();
    await t.tap(find.text('Change PIN'));
    await t.pumpAndSettle();
    await enter(t, '000000');
    await settle(t, () => find.text('Wrong PIN').evaluate().isNotEmpty);
    await t.runAsync(() => state.changePin('correct horse', password: true));
    state.lock();
    await t.pumpAndSettle();
    expect(find.text('Enter your password'), findsOneWidget);
    await t.enterText(find.byType(CupertinoTextField), 'correct horse');
    await t.pump();
    await shot(t, '9-password');
    await t.tap(find.text('Continue'));
    await settle(t, () => state.gate == Gate.open);
    await finish(t);
  });

  testWidgets('a password can be chosen at setup', (t) async {
    await start(t);
    await agree(t);
    await t.ensureVisible(find.text('Use a Password Instead'));
    await t.tap(find.text('Use a Password Instead'));
    await t.pump();
    for (var i = 0; i < 2; i++) {
      await t.enterText(find.byType(CupertinoTextField), 'battery staple');
      await t.pump();
      await t.tap(find.text('Continue'));
      await t.pump();
    }
    await settle(t, () => state.gate == Gate.open);
    expect(state.password, isTrue);
    await finish(t);
  });

  testWidgets('a photo can be opened again, and is wiped with the conversation', (t) async {
    await start(t);
    await setUpPin(t);
    state.call(practiceId);
    await settle(t, () => state.active!.state == CallState.live);
    // The practice contact has no camera, so play its part from here.
    final hub = LoopbackHub(), secret = randomBytes(32);
    final me = Messenger(hub.connect())..setContacts({'x': PairKeys(secret, 0)});
    final other = Messenger(hub.connect())..setContacts({'x': PairKeys(secret, 1)});
    me.call('x');
    await settle(t, () => other.state == CallState.incoming);
    other.accept();
    await settle(t, () => me.state == CallState.live);
    final png = (await t.runAsync(() async {
      final r = ui.PictureRecorder();
      Canvas(r).drawColor(const Color(0xFFFF8800), BlendMode.src);
      final img = await r.endRecording().toImage(30, 40);
      return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    }))!;
    expect(other.conversation!.sendMedia(MediaKind.photo, png), isTrue);
    await settle(t, () => me.conversation!.messages.any((m) => m.media?.state == MediaState.ready));
    final bytes = me.conversation!.openMedia(me.conversation!.messages.last)!;
    await t.runAsync(prepareLook);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    var checks = 0;
    for (var i = 0; i < 2; i++) {
      unawaited(nav.push(CupertinoPageRoute<void>(
          builder: (_) => MediaScreen(MediaKind.photo, bytes, checked: checks > 0, onChecked: () => checks++))));
      await settle(t, () => find.byType(RawImage).evaluate().any((e) => (e.widget as RawImage).image?.width == 30));
      await t.pump(const Duration(seconds: 60));
      expect(find.byType(MediaScreen), findsOneWidget);
      await t.tap(icon('Close'));
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      expect(find.byType(MediaScreen), findsNothing);
    }
    expect(checks, 1);
    expect(bytes, png);
    me.hangUp();
    expect(bytes.every((b) => b == 0), isTrue);
    me.dispose();
    other.dispose();
    await finish(t);
  });

  testWidgets('allowing nudity is asked once, private, and never for right now', (t) async {
    await start(t);
    await setUpPin(t);
    final secret = randomBytes(32), hub = LoopbackHub();
    await t.runAsync(() => state.addContact(PairResult(secret, 0, '000000'), '🦊'));
    state.connectTo(hub.connect());
    final other = Messenger(hub.connect())..setContacts({'me': PairKeys(secret, 1)});
    final fox = state.contacts.single;
    Future<Conversation> talk() async {
      other.call('me');
      await settle(t, () => state.active?.state == CallState.incoming);
      state.active!.accept();
      await settle(t, () => state.active?.state == CallState.live && other.state == CallState.live);
      // The other side needs the new secret for next time.
      return state.active!.conversation!;
    }

    var c = await talk();
    expect(fox.nudity, isNull);
    expect(state.allowsNudity(c), isFalse);

    // A blocked photo offers the choice, with blocking as the main button.
    final bytes = File('test/painting.jpg').readAsBytesSync();
    await t.runAsync(prepareLook);
    unawaited(t.state<NavigatorState>(find.byType(Navigator).first).push(CupertinoPageRoute<void>(
        builder: (_) => MediaScreen(MediaKind.photo, bytes,
            onRefused: () => wipe(bytes), allow: state.allowsNudity(c), ask: () => state.askAboutNudity(c)))));
    await settle(t, () => find.text('Photo Blocked').evaluate().isNotEmpty);
    expect(find.text('Keep Blocking'), findsOneWidget);
    await shot(t, '17-blocked');
    // Just closing it means no, and it is never asked again.
    expect(fox.nudity, isFalse);
    expect(state.askAboutNudity(c), isNull);
    await t.tap(find.text('Other Options'));
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 600));
    await shot(t, '18-nudity');
    final sent = c.messages.length;
    await t.tap(find.text('I Am 18 or Over, Allow'));
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 600));
    expect(fox.nudity, isTrue);
    expect(bytes.every((b) => b == 0), isTrue, reason: 'still deleted');
    expect(state.allowsNudity(c), isFalse, reason: 'not in this conversation');
    expect(c.messages.length, sent, reason: 'nobody is told');

    state.active!.hangUp();
    await settle(t, () => state.active?.state != CallState.live && other.state != CallState.live);
    final keys = fox.keys;
    other.setContacts({'me': PairKeys(keys.secret, 1)});
    c = await talk();
    expect(fox.nudityFrom, isNotNull, reason: 'this phone cannot ask Apple');
    expect(state.allowsNudity(c), isFalse, reason: 'a day has not passed');
    fox.nudityFrom = DateTime.now().subtract(const Duration(minutes: 1));
    expect(state.allowsNudity(c), isTrue, reason: 'the day has passed');
    // Turning it off counts at once.
    await t.runAsync(() => state.setNudity(fox, false));
    expect(state.allowsNudity(c), isFalse);
    other.dispose();
    await finish(t);
  });

  testWidgets('someone Apple calls a minor is never offered nudity', (t) async {
    await start(t);
    await setUpPin(t);
    await t.runAsync(() async {
      for (final a in ['🦊', '🐳']) {
        await state.addContact(PairResult(randomBytes(32), 0, '000000'), a);
      }
      // Allowed earlier, for example on someone else's word.
      await state.setNudity(state.contacts[0], true);
    });
    final [fox, whale] = state.contacts;

    Future<void> openPage(Contact p) async {
      await t.pumpAndSettle();
      await t.tap(find.byKey(ValueKey(p.id)));
      await t.pumpAndSettle();
    }

    Future<void> back() async {
      t.state<NavigatorState>(find.byType(Navigator).first).pop();
      await t.pumpAndSettle();
    }

    // Never asked about: the page suggests nothing.
    await openPage(whale);
    expect(find.text('Allow Nudity'), findsNothing);
    await back();

    // Not shared: on the person's own word, after a day.
    await t.runAsync(() => state.setNudity(whale, false));
    state
      ..canAskPhone = (() async => true)
      ..askPhone = () async => Age.unknown;
    await openPage(whale);
    await t.tap(find.byType(CupertinoSwitch));
    await t.pumpAndSettle();
    expect(find.textContaining('never sees your birthday'), findsOneWidget);
    await t.tap(find.text('Continue'));
    await t.pumpAndSettle();
    expect(find.textContaining('starts in 24 hours'), findsOneWidget);
    await t.tap(find.text('I Am 18 or Over, Allow'));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pumpAndSettle();
    expect((whale.nudity, state.isMinor), (true, false));
    expect(whale.nudityFrom!.difference(DateTime.now()).inMinutes, inInclusiveRange(1438, 1440));
    expect(find.textContaining('Starts 24 hours after'), findsOneWidget);
    await t.tap(find.byType(CupertinoSwitch));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pumpAndSettle();
    expect((whale.nudity, whale.nudityFrom), (false, null));
    state.canAskPhone = () async => false;

    state.askPhone = () async => Age.minor;
    await t.tap(find.byType(CupertinoSwitch));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await t.pumpAndSettle();
    expect(find.text('Nudity Stays Blocked'), findsOneWidget);
    expect(find.textContaining('18'), findsNothing);
    await t.tap(find.text('Done'));
    await t.pumpAndSettle();
    expect(find.text('Allow Nudity'), findsNothing, reason: 'no longer offered');
    expect(fox.nudity, isFalse, reason: 'turned off everywhere');
    await t.runAsync(() => state.setNudity(fox, true));
    expect(fox.nudity, isFalse);
    // Remembered, but not forever: people grow up.
    final saved = VaultData.fromJson(jsonDecode(jsonEncode(state.data.toJson())) as Map<String, dynamic>);
    expect(saved.minorUntil!.difference(DateTime.now()).inDays, inInclusiveRange(180, 183));
    await finish(t);
  });

  testWidgets('sending a photo shows its progress and counts once', (t) async {
    await start(t);
    await setUpPin(t);
    state.call(practiceId);
    await settle(t, () => state.active!.state == CallState.live);
    final photo = randomBytes(60000);
    expect(state.sendMedia(MediaKind.photo, photo), isNull);
    expect(photo.every((b) => b == 0), isTrue);
    await t.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Sending photo'), findsOneWidget);
    await settle(t, () => find.text('Photo delivered').evaluate().isNotEmpty);
    await shot(t, '13-photo');
    expect(state.sendMedia(MediaKind.video, Uint8List(maxVideoBytes + 1)), contains('too large'));
    await finish(t);
  });

  group('purchases', () {
    var owned = <String>[];
    setUp(() {
      owned = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('vibeinstantchat/store'), (c) async => switch (c.method) {
                'products' => {Purchases.plusId: r'$4.99', Purchases.looksId: r'$1.99'},
                'buy' => () {
                    if (c.arguments == Purchases.looksId) throw PlatformException(code: 'cancelled');
                    owned.add(c.arguments as String);
                    return 'bought';
                  }(),
                _ => owned,
              });
    });
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('vibeinstantchat/store'), null));

    testWidgets('Plus doubles the messages, and only while owned', (t) async {
      await start(t);
      await setUpPin(t);
      expect(state.data.quota.limit, 100);
      await t.tap(icon('Settings'));
      await t.pumpAndSettle();
      await t.tap(find.text('vibeinstantchat Plus'));
      await t.pumpAndSettle();
      await shot(t, '14-plus');
      await t.tap(find.text(r'$4.99'));
      await t.pumpAndSettle();
      expect(state.data.quota.limit, 200);
      await t.tap(find.text(r'$1.99'));
      await t.pumpAndSettle();
      expect(state.purchases.looks, isFalse);
      owned = []; // Refunded.
      await t.tap(find.text('Restore Purchases'));
      await t.pumpAndSettle();
      expect(find.text('No purchases found.'), findsOneWidget);
      expect(state.data.quota.limit, 100);
      await finish(t);
    });

    testWidgets('locked colours lead to the shop, bought ones apply', (t) async {
      await start(t);
      await setUpPin(t);
      await t.tap(icon('Settings'));
      await t.pumpAndSettle();
      await t.tap(find.text('Icon and Colour'));
      await t.pumpAndSettle();
      await shot(t, '15-looks');
      await t.tap(find.text('Pink'));
      await t.pumpAndSettle();
      expect(find.byType(PlusScreen), findsOneWidget);
      expect(tint, CupertinoColors.systemBlue);
      t.state<NavigatorState>(find.byType(Navigator).first).pop();
      await t.pumpAndSettle();
      owned = [Purchases.looksId];
      await t.runAsync(state.purchases.refresh);
      await t.pumpAndSettle();
      await t.tap(find.text('Pink'));
      await t.pumpAndSettle();
      expect(tint, CupertinoColors.systemPink);
      state.lock();
      expect(tint, CupertinoColors.systemBlue);
      await finish(t);
    });
  });

  testWidgets('a jailbroken phone is locked out, even mid-conversation', (t) async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const ch = MethodChannel('vibeinstantchat/integrity');
    var found = <String>[];
    m.setMockMethodCallHandler(ch, (_) async => found);
    addTearDown(() => m.setMockMethodCallHandler(ch, null));
    await start(t);
    await setUpPin(t);
    state.call(practiceId);
    await settle(t, () => state.active!.state == CallState.live);
    found = ['injected code evil.dylib'];
    await t.pump(const Duration(seconds: 31));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('This Phone Is Not Safe'), findsOneWidget);
    expect(find.textContaining('evil.dylib'), findsOneWidget);
    expect(state.active, isNull);
    await shot(t, '16-unsafe');
    await finish(t);
  });

  test('deleting the app erases its keys, updating does not', () async {
    final dir = await Directory.systemTemp.createTemp('vibeinstantchat');
    final s = MemoryStore()..data['v'] = 'vault';
    final m = InstallMarker(s, () async => dir);
    await m.check(); // Updated from a version without a marker.
    expect(s.data['v'], 'vault');
    await m.write();
    await m.check();
    expect(s.data['v'], 'vault');
    await dir.delete(recursive: true); // Deleted and installed again.
    await m.check();
    expect(s.data, isEmpty);
  });

  test('pairing works through Bluetooth-sized packets', () async {
    late PacketLink a, b;
    a = PacketLink((p) async => b.onPacket(Uint8List.fromList(p)), 20);
    b = PacketLink((p) async => a.onPacket(Uint8List.fromList(p)), 182);
    final r = await Future.wait([Pairing.initiate(a), Pairing.respond(b)]);
    expect(r[0].code, r[1].code);
    expect(r[0].secret, r[1].secret);
  });
}
