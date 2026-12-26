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
import 'package:vibeinstantchat/screens/chat.dart';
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

  /// Saved chats by key, so that another key finds nothing, as with files.
  final stores = <String, MemoryThreadStore>{};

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

  /// Waits for something that needs both real work and the fake clock.
  Future<void> both(WidgetTester t, Future<void> work) async {
    var done = false;
    unawaited(work.whenComplete(() => done = true));
    await settle(t, () => done);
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
    stores.clear();
    state = AppState(
        store: MemoryStore(),
        chatStore: (key) => stores.putIfAbsent(base64.encode(key), MemoryThreadStore.new),
        argonKiB: 64,
        watchScreen: false);
    await t.runAsync(state.load);
    await t.pumpWidget(RepaintBoundary(key: const Key('shot'), child: InstantchatApp(state)));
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
    await settle(t, () => state.gate == Gate.open && state.chats != null);
    if (tutorial) return;
    await t.tap(find.text('Skip'));
    await t.pump();
  }

  /// Someone else, on the same pretend relay as [state].
  Future<Threads> friend(WidgetTester t, LoopbackHub hub, String avatar) async {
    final secret = randomBytes(32);
    late Threads f;
    await t.runAsync(() async {
      await state.addContact(PairResult(Uint8List.fromList(secret), 0, '000000'), avatar);
      f = Threads(hub.connect(), MemoryThreadStore());
      await f.open();
      await f.add('me', secret, 1);
    });
    addTearDown(f.dispose);
    return f;
  }

  Future<LoopbackHub> online(WidgetTester t) async {
    final hub = LoopbackHub();
    await both(t, state.connectTo(hub.connect()));
    return hub;
  }

  Future<void> unlock(WidgetTester t) async {
    await enter(t, '123456');
    await settle(t, () => state.gate == Gate.open && state.chats != null);
  }

  Future<void> openChat(WidgetTester t, String id) async {
    await t.tap(find.byKey(ValueKey(id)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 700));
  }

  Future<void> finish(WidgetTester t) async {
    state.lock();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 30));
  }

  testWidgets('set a PIN, practise a chat, leave', (t) async {
    await start(t);
    await shot(t, '1-setup');
    await setUpPin(t, tutorial: true);
    await shot(t, '2-tutorial');
    expect(state.data.newcomer, isTrue);
    await t.tap(find.text('Try a Chat'));
    await settle(t, () => find.byType(ThreadScreen).evaluate().isNotEmpty);
    Thread chat() => state.chatsOf(practiceId)![practiceId]!;
    await settle(t, () => chat().messages.isNotEmpty);
    await t.enterText(find.byType(CupertinoTextField), 'hello there');
    await t.tap(icon('Send'));
    await settle(t, () => chat().messages.length >= 3);
    expect(find.text('hello there'), findsOneWidget);
    expect(find.text('Delivered'), findsOneWidget);
    expect(state.data.quota.remaining(DateTime.now()), 100, reason: 'practice is free');
    await shot(t, '4-chat');
    t.state<NavigatorState>(find.byType(Navigator).first).pop();
    await t.pumpAndSettle();
    expect(state.chatsOf(practiceId), isNull);
    // Practice is gone from home, and stays gone, but is in Settings.
    expect(icon('Add'), findsOneWidget);
    expect(find.text('Nobody Here Yet'), findsOneWidget);
    await shot(t, '2b-home');
    state.lock();
    await t.pump();
    await unlock(t);
    expect(find.text('Nobody Here Yet'), findsOneWidget);
    await t.tap(icon('Settings'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('Tutorial'), 200);
    await t.tap(find.text('Tutorial'));
    await t.pumpAndSettle();
    expect(find.text('Skip'), findsNothing);
    await t.tap(find.text('Try a Chat'));
    await settle(t, () => find.byType(ThreadScreen).evaluate().isNotEmpty);
    await finish(t);
  });

  testWidgets('chats wait, arrive, are saved and can disappear', (t) async {
    await start(t);
    await setUpPin(t);
    final hub = await online(t), fox = await friend(t, hub, '🦊');
    final id = state.contacts.single.id;
    await t.runAsync(() => fox.sendText(fox['me']!, 'Are you around?'));
    await settle(t, () => state.chats!.unread == 1);
    expect(find.text('Are you around?'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    await shot(t, '3-list');
    await openChat(t, id);
    await settle(t, () => state.chats!.unread == 0);
    await t.enterText(find.byType(CupertinoTextField), 'Always');
    await t.tap(icon('Send'));
    await settle(t, () => find.text('Delivered').evaluate().isNotEmpty);
    expect(fox['me']!.last!.text, 'Always');
    expect(hub.waiting, isEmpty, reason: 'the relay has forgotten it');
    expect(state.data.quota.remaining(DateTime.now()), 99);

    // Away: it waits, also while this app is closed.
    await t.runAsync(() async => fox.dispose());
    await t.enterText(find.byType(CupertinoTextField), 'See you at nine');
    await t.tap(icon('Send'));
    await settle(t, () => find.text('Sent').evaluate().isNotEmpty);
    expect(hub.waiting, hasLength(1));
    await shot(t, '5-sent');
    state.lock();
    await t.pumpAndSettle();
    expect(find.text('See you at nine'), findsNothing);
    await unlock(t);
    expect(find.text('You: See you at nine'), findsOneWidget);
    await openChat(t, id);
    expect(find.text('Are you around?'), findsOneWidget);

    await t.tap(find.bySemanticsLabel('Chat details'));
    await t.pumpAndSettle();
    await shot(t, '5b-details');
    await t.tap(find.text('Disappearing Messages'));
    await t.pumpAndSettle();
    await t.tap(find.text('1 hour'));
    await settle(t, () => state.chats![id]!.timer == const Duration(hours: 1));
    await shot(t, '5c-timer');
    final nav = t.state<NavigatorState>(find.byType(Navigator).first)..pop();
    await t.pumpAndSettle();
    expect(find.text('1 hour'), findsOneWidget);
    await t.tap(find.text('Remove'));
    await t.pumpAndSettle();
    await t.tap(find.text('Remove').last);
    await settle(t, () => state.contacts.isEmpty);
    await t.pumpAndSettle();
    expect(nav.canPop(), isFalse);
    expect(find.text('Nobody Here Yet'), findsOneWidget);
    await finish(t);
  });

  testWidgets('people can be named, on this phone only', (t) async {
    await start(t);
    await setUpPin(t);
    final hub = await online(t), fox = await friend(t, hub, '🦊');
    await friend(t, hub, '🌵');
    final c = state.contacts.first;
    await t.pumpAndSettle();
    await openChat(t, c.id);
    await t.tap(find.bySemanticsLabel('Chat details'));
    await t.pumpAndSettle();
    await t.tap(find.text('Add Name'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(CupertinoTextField).last, '  Robin\u202E Longname of the Seven Hills and more ');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(c.name, startsWith('Robin'));
    expect(c.name!.length, lessThanOrEqualTo(30));
    expect(c.name, isNot(contains('\u202E')));
    expect(find.text('Change Name'), findsOneWidget);
    await shot(t, '20-details-named');
    Navigator.of(t.element(find.text('Change Name'))).pop();
    await t.pumpAndSettle();
    expect(find.text(c.name!), findsOneWidget);
    await t.runAsync(() => fox.sendText(fox['me']!, 'Are you around?'));
    await settle(t, () => find.text('Are you around?').evaluate().isNotEmpty);
    await shot(t, '20-chat-named');
    t.state<NavigatorState>(find.byType(Navigator).first).popUntil((r) => r.isFirst);
    await t.pumpAndSettle();
    expect(find.text(c.name!), findsOneWidget);
    await shot(t, '20-list-named');
    await t.tap(icon('Add'));
    await t.pumpAndSettle();
    await t.tap(find.text('New Group'));
    await t.pumpAndSettle();
    expect(find.text(c.name!), findsWidgets);
    expect(t.takeException(), isNull);
    await shot(t, '20-group-named');
    // Still there after unlocking again, and taken away by an empty one.
    state.lock();
    await t.pumpAndSettle();
    await unlock(t);
    expect(state.contacts.first.name, c.name);
    await t.runAsync(() => state.setName(state.contacts.first, '  '));
    expect(state.contacts.first.name, isNull);
    state.lock();
    await t.pumpAndSettle();
  });

  testWidgets('too much waiting is refused, and says what helps', (t) async {
    await start(t);
    await setUpPin(t);
    await t.runAsync(() => state.addContact(PairResult(randomBytes(32), 0, '000000'), '🦊'));
    final chat = state.chats![state.contacts.single.id]!;
    String? e;
    await t.runAsync(() async {
      for (var i = 0; i < WaitLimits.free.messages; i++) {
        expect(await state.sendText(chat, '$i'), isNull);
      }
      e = await state.sendText(chat, 'more');
    });
    expect(e, contains('instantchat Plus'));
    expect(state.data.quota.remaining(DateTime.now()), 50, reason: 'refused ones do not count');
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
    await both(t, state.setRelay('ws://${'a' * 56}.onion/s1#${'K' * 43}'));
    await t.pump();
    expect(state.status, 'This relay needs Ultra Secure');
    expect(ultra().onChanged, isNotNull);
    await both(t, state.setUltra(true));
    await t.pump();
    expect(state.status, 'Connecting through Tor…');
    await both(t, state.setRelay('192.168.1.20'));
    expect(state.online, isFalse);
    expect(state.status, 'This relay does not support Ultra Secure');
    await both(t, state.setRelay(null));
    await both(t, state.setUltra(false));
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
    final hub = await online(t);
    final guests = [await friend(t, hub, '🦊'), await friend(t, hub, '🐳')];
    await t.pump(const Duration(milliseconds: 100));
    await t.tap(icon('Add'));
    await t.pumpAndSettle();
    await t.tap(find.text('New Group'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey(state.contacts[0].id)).last);
    await t.tap(find.byKey(ValueKey(state.contacts[1].id)).last);
    await t.pump();
    await shot(t, '10-group-pick');
    await t.tap(find.text('Create'));
    await settle(t, () => find.byType(ThreadScreen).evaluate().isNotEmpty);
    final group = state.chats!.list.firstWhere((g) => g.isGroup);
    await settle(t, () => guests.every((g) => g[group.id] != null));
    await t.runAsync(() async {
      await guests[0].sendText(guests[0][group.id]!, 'Is everyone here?');
      await guests[1].sendText(guests[1][group.id]!, 'I am. Where are we meeting?');
      expect(await state.sendText(group, 'By the river, at nine'), isNull);
    });
    // Never in groups, not even for people it is allowed with.
    for (final p in state.contacts) {
      p.nudity = true;
    }
    expect(state.allowsNudity(state.contactOf(group)), isFalse);
    expect(state.askAboutNudity(state.contactOf(group)), isNull);
    for (final g in [...guests, state.chats!]) {
      await settle(t, () => g[group.id]!.messages.where((m) => m.kind == ChatKind.text).length == 3);
    }
    // Neither guest has met the other.
    expect(guests[1][group.id]!.messages.map((m) => m.text), contains('Is everyone here?'));
    expect(find.text('Is everyone here?'), findsOneWidget);
    await shot(t, '11-group-chat');
    final nav = t.state<NavigatorState>(find.byType(Navigator).first)..popUntil((r) => r.isFirst);
    await t.pumpAndSettle();
    await shot(t, '12-group-list');
    unawaited(nav.push(CupertinoPageRoute<void>(builder: (_) => ThreadScreen(group.id))));
    await t.pumpAndSettle();
    await t.runAsync(() => guests[0].remove(guests[0][group.id]!));
    await settle(t, () => find.text('left').evaluate().isNotEmpty);
    await t.pumpAndSettle();
    t.state<NavigatorState>(find.byType(Navigator).first).pop();
    await t.pumpAndSettle();
    await finish(t);
  });

  testWidgets('leaving the app locks it and closes the chats', (t) async {
    await start(t);
    await setUpPin(t);
    final hub = await online(t);
    await friend(t, hub, '🦊');
    await t.pump();
    final id = state.contacts.single.id;
    await openChat(t, id);
    expect(state.viewing, id);
    await t.runAsync(() => state.sendText(state.chats![id]!, 'secret'));
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pump();
    expect(state.chats, isNull);
    expect(state.gate, Gate.locked);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pumpAndSettle();
    expect(find.text('Enter your PIN'), findsOneWidget);
    expect(find.text('secret'), findsNothing);
    await finish(t);
  });

  testWidgets('duress PIN opens an ordinary empty app', (t) async {
    await start(t);
    await setUpPin(t);
    await t.runAsync(() async {
      await state.addContact(PairResult(randomBytes(32), 0, '000000'), '🦊');
      await state.sendText(state.chats!.list.single, 'secret');
      expect(await state.setDuressPin('999999'), isTrue);
    });
    state.lock();
    await t.pump();
    await enter(t, '000000');
    await settle(t, () => find.text('Wrong PIN').evaluate().isNotEmpty);
    await enter(t, '999999');
    await settle(t, () => state.gate == Gate.open && state.chats != null);
    expect(stores, hasLength(2), reason: 'a new key, which does not open the old chats');
    expect(state.chats!.list, isEmpty);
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

  testWidgets('a photo can be opened again, until it is deleted', (t) async {
    await start(t);
    await setUpPin(t);
    final hub = await online(t), fox = await friend(t, hub, '🦊');
    await t.pump();
    final png = (await t.runAsync(() async {
      final r = ui.PictureRecorder();
      Canvas(r).drawColor(const Color(0xFFFF8800), BlendMode.src);
      final img = await r.endRecording().toImage(30, 40);
      return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    }))!;
    await t.runAsync(prepareLook);
    final chat = state.chats!.list.single;
    await openChat(t, chat.id);
    await t.runAsync(() => fox.sendMedia(fox['me']!, MediaKind.photo, png));
    await settle(t, () => find.text('Tap to view photo').evaluate().isNotEmpty);
    for (var i = 0; i < 2; i++) {
      expect(chat.last!.checked, i > 0);
      await t.tap(find.text('Tap to view photo'));
      await settle(t, () => find.byType(RawImage).evaluate().any((e) => (e.widget as RawImage).image?.width == 30));
      await t.pump(const Duration(seconds: 60));
      expect(find.byType(MediaScreen), findsOneWidget);
      await t.tap(icon('Close'));
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      expect(find.byType(MediaScreen), findsNothing);
    }
    expect(stores.values.single.media, hasLength(1));
    await t.longPress(find.text('Tap to view photo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete on This Phone'));
    await settle(t, () => chat.messages.isEmpty);
    expect(stores.values.single.media, isEmpty);
    await finish(t);
  });

  testWidgets('allowing nudity is asked once, private, and never for right now', (t) async {
    lookLimit = .5; // The painting used here scores lower than a photo would.
    addTearDown(() => lookLimit = .9);
    await start(t);
    await setUpPin(t);
    final hub = await online(t);
    await friend(t, hub, '🦊');
    var fox = state.contacts.single;
    final chat = state.chats!.list.single;
    expect(fox.nudity, isNull);
    expect(state.allowsNudity(fox), isFalse);

    // A blocked photo offers the choice, with blocking as the main button.
    final bytes = File('test/painting.jpg').readAsBytesSync();
    await t.runAsync(prepareLook);
    unawaited(t.state<NavigatorState>(find.byType(Navigator).first).push(CupertinoPageRoute<void>(
        builder: (_) => MediaScreen(MediaKind.photo, bytes,
            onRefused: () => wipe(bytes), allow: state.allowsNudity(fox), ask: () => state.askAboutNudity(fox)))));
    await settle(t, () => find.text('Photo Blocked').evaluate().isNotEmpty);
    expect(find.text('Keep Blocking'), findsOneWidget);
    await shot(t, '17-blocked');
    // Just closing it means no, and it is never asked again.
    expect(fox.nudity, isFalse);
    expect(state.askAboutNudity(fox), isNull);
    await t.tap(find.text('Other Options'));
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 600));
    await shot(t, '18-nudity');
    await t.tap(find.text('I Am 18 or Over, Allow'));
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 600));
    expect(fox.nudity, isTrue);
    expect(bytes.every((b) => b == 0), isTrue, reason: 'still deleted');
    expect(chat.all, isEmpty, reason: 'nobody is told');
    expect(fox.nudityFrom, isNotNull, reason: 'this phone cannot ask Apple');
    fox.nudityFrom = DateTime.now().subtract(const Duration(minutes: 1));
    expect(state.allowsNudity(fox), isFalse, reason: 'not before unlocking again');
    await t.runAsync(() => state.setAvatar(fox, '🐺')); // Saves.

    state.lock();
    await t.pumpAndSettle();
    await unlock(t);
    fox = state.contacts.single;
    expect(state.allowsNudity(fox), isTrue, reason: 'the day has passed');
    fox.nudityFrom = DateTime.now().add(const Duration(hours: 1));
    expect(state.allowsNudity(fox), isFalse, reason: 'a day has not passed');
    fox.nudityFrom = null;
    // Turning it off counts at once.
    await t.runAsync(() => state.setNudity(fox, false));
    expect(state.allowsNudity(fox), isFalse);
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
      await t.tap(find.bySemanticsLabel('Chat details'));
      await t.pumpAndSettle();
    }

    Future<void> back() async {
      t.state<NavigatorState>(find.byType(Navigator).first).popUntil((r) => r.isFirst);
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
    final hub = await online(t);
    await friend(t, hub, '🦊');
    await t.pump();
    final chat = state.chats!.list.single;
    await openChat(t, chat.id);
    final photo = randomBytes(390000);
    await t.runAsync(() async => expect(await state.sendMedia(chat, MediaKind.photo, photo), isNull));
    expect(photo.every((b) => b == 0), isTrue);
    await settle(t, () => find.textContaining('Sending photo').evaluate().isNotEmpty);
    await settle(t, () => find.text('Delivered').evaluate().isNotEmpty);
    expect(state.data.quota.remaining(DateTime.now()), 99);
    await shot(t, '13-photo');
    expect(await state.sendMedia(chat, MediaKind.video, Uint8List(maxVideoBytes + 1)), contains('too large'));
    await finish(t);
  });

  group('purchases', () {
    var owned = <String>[];
    setUp(() {
      owned = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('vibeinstantchat/store'), (c) async => switch (c.method) {
                'products' => {
                  for (final e in Purchases.plusProducts.entries)
                    e.key: [r'$4.99', r'$9.99', r'$14.99'][e.value.$2 - e.value.$1 - 1],
                  Purchases.looksId: r'$1.99',
                },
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

    testWidgets('Plus adds messages, and only while owned', (t) async {
      await start(t);
      await setUpPin(t);
      expect(state.data.quota.limit, 100);
      await t.tap(icon('Settings'));
      await t.pumpAndSettle();
      await t.tap(find.text('instantchat Plus'));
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
      expect(find.textContaining('No purchases found.'), findsOneWidget);
      expect(state.data.quota.limit, 100);
      await finish(t);
    });

    testWidgets('more Plus costs only the difference', (t) async {
      await start(t);
      await setUpPin(t);
      final p = state.purchases;
      expect([1, 2, 3].map(p.wayTo), [Purchases.plusId, '${Purchases.plusId}200', '${Purchases.plusId}300']);
      await t.tap(icon('Settings'));
      await t.pumpAndSettle();
      await t.tap(find.text('instantchat Plus'));
      await t.pumpAndSettle();
      await shot(t, '14-plus-none');
      for (final price in [r'$4.99', r'$9.99', r'$14.99']) {
        expect(find.text(price), findsOneWidget);
      }
      await t.tap(find.text(r'$4.99'));
      await t.pumpAndSettle();
      expect(state.data.quota.limit, 200);
      // From 200: 300 for 4.99 instead of 9.99, 400 for 9.99 instead of 14.99.
      expect(find.text(r'$4.99'), findsOneWidget);
      expect(find.text(r'$9.99'), findsNWidgets(2));
      expect(find.text(r'$14.99'), findsOneWidget);
      await shot(t, '14-plus-some');
      await t.tap(find.text(r'$4.99'));
      await t.pumpAndSettle();
      expect(owned.last, '${Purchases.plusId}100to200');
      expect(state.data.quota.limit, 300);
      await t.tap(find.text(r'$4.99'));
      await t.pumpAndSettle();
      expect(owned.last, '${Purchases.plusId}200to300');
      expect(state.data.quota.limit, 400);
      expect(find.textContaining('difference'), findsNothing);
      await shot(t, '14-plus-all');

      // The first one refunded: what was paid for stays, and the gap can be filled.
      owned.remove(Purchases.plusId);
      await t.runAsync(p.refresh);
      expect(p.level, 2);
      expect(p.wayTo(3), Purchases.plusId);
      // A larger one and a step that overlaps do not count twice.
      owned = ['${Purchases.plusId}200', '${Purchases.plusId}100to200'];
      await t.runAsync(p.refresh);
      expect(p.level, 2);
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

  testWidgets('a jailbroken phone is locked out, even in a chat', (t) async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const ch = MethodChannel('vibeinstantchat/integrity');
    var found = <String>[];
    m.setMockMethodCallHandler(ch, (_) async => found);
    addTearDown(() => m.setMockMethodCallHandler(ch, null));
    await start(t);
    await setUpPin(t);
    await t.runAsync(state.practise);
    found = ['injected code evil.dylib'];
    await t.pump(const Duration(seconds: 31));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('This Phone Is Not Safe'), findsOneWidget);
    expect(find.textContaining('evil.dylib'), findsOneWidget);
    expect((state.chats, state.chatsOf(practiceId)), (null, null));
    await shot(t, '16-unsafe');
    await finish(t);
  });

  test('deleting the app erases its keys, updating does not', () async {
    final dir = await Directory.systemTemp.createTemp('instantchat');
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
