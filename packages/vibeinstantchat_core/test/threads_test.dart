import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

class Phone {
  Phone(this.world, this.name);
  final World world;
  final String name;
  MemoryThreadStore store = MemoryThreadStore();
  late LoopbackTransport link;
  late Threads app;
  bool on = false;

  void start() {
    link = world.hub.connect();
    app = Threads(link, store, now: world.now);
    unawaited(app.open());
    on = true;
    world.wait(1);
  }

  /// As when the app is left, or killed.
  void stop() {
    unawaited(app.dispose());
    unawaited(link.close());
    on = false;
    world.async.flushMicrotasks();
  }

  Thread operator [](Phone p) => app[p.name]!;
  List<String> texts(Phone p) => [for (final m in this[p].messages) m.text];
}

/// Hangs up at anything it does not know, like minute's relay.
class _OldRelay extends NoRelay {
  _OldRelay() {
    Timer(const Duration(seconds: 1), () => _set(true));
  }
  final _changes = StreamController<bool>.broadcast(sync: true);
  int asked = 0;
  @override
  bool isOnline = false;
  void _set(bool on) => _changes.add(isOnline = on);
  @override
  Stream<bool> get online => _changes.stream;
  @override
  void hello() {
    asked++;
    Timer(const Duration(milliseconds: 100), () => _set(false));
    Timer(const Duration(seconds: 2), () => _set(true));
  }
}

class World {
  World(this.async);
  final FakeAsync async;
  final hub = LoopbackHub();
  final _start = DateTime.utc(2027, 1, 1, 12);
  DateTime now() => _start.add(async.elapsed);
  void wait(int seconds) => async.elapse(Duration(seconds: seconds));

  Phone phone(String name) => Phone(this, name)..start();
  void pair(Phone a, Phone b) {
    final s = randomBytes(32);
    unawaited(a.app.add(b.name, Uint8List.fromList(s), 0));
    unawaited(b.app.add(a.name, s, 1));
    wait(1);
  }

  T done<T>(Future<T> f) {
    late T out;
    f.then((v) => out = v);
    async.flushMicrotasks();
    return out;
  }

  SendResult say(Phone from, Phone to, String text) =>
      done(from.app.sendText(from[to], text));
  ChatState state(Phone from, Phone to) => from[to].last!.state(now());
}

void world(String name, void Function(World w, Phone a, Phone b) body) =>
    test(name, () => fakeAsync((async) {
          final w = World(async), a = w.phone('ann'), b = w.phone('bob');
          w.pair(a, b);
          body(w, a, b);
          for (final p in [a, b]) {
            if (p.on) p.stop();
          }
        }));

void main() {
  world('both write first, without asking, and the relay forgets', (w, a, b) {
    expect(w.say(a, b, 'hello'), SendResult.ok);
    expect(w.say(b, a, 'hi'), SendResult.ok);
    w.wait(2);
    expect(a.texts(b), unorderedEquals(['hello', 'hi']));
    expect(b.texts(a), unorderedEquals(['hello', 'hi']));
    for (var i = 0; i < 40; i++) {
      w.say(i.isEven ? a : b, i.isEven ? b : a, 'n$i');
      w.wait(1);
    }
    expect(a.texts(b).skip(2), [for (var i = 0; i < 40; i++) 'n$i']);
    expect(b.texts(a).skip(2), [for (var i = 0; i < 40; i++) 'n$i']);
    expect(a[b].messages.where((m) => m.mine).every((m) => m.state(w.now()) == ChatState.delivered), isTrue);
    expect(w.hub.waiting, isEmpty);
    expect(a[b].unread, 21);
    a.app.markRead(a[b]);
    expect(a.app.unread, 0);
    // From the first reply on, keys no longer follow from the pairing secret.
    expect(a[b].peers.single.ratchet.step, greaterThan(10));
  });

  world('messages wait for someone away, and survive closing both apps', (w, a, b) {
    b.stop();
    for (final t in ['one', 'two', 'three']) {
      w.say(a, b, t);
    }
    w.wait(3);
    expect(w.state(a, b), ChatState.waiting);
    expect(w.hub.waiting, hasLength(3));
    expect(w.hub.bells, isNotEmpty);
    a.stop();
    w.wait(20 * 3600);
    b.start();
    w.wait(2);
    expect(b.texts(a), ['one', 'two', 'three']);
    expect(b[a].messages.first.at.toUtc(), DateTime.utc(2027, 1, 1, 12).add(const Duration(seconds: 3)));
    w.say(b, a, 'back');
    w.wait(2);
    expect(w.state(b, a), ChatState.waiting);
    a.start();
    w.wait(2);
    expect(a.texts(b), ['one', 'two', 'three', 'back']);
    expect(a[b].messages.every((m) => m.state(w.now()) == ChatState.delivered), isTrue);
    w.wait(2);
    expect(w.state(b, a), ChatState.delivered);
    expect(w.hub.waiting, isEmpty);
  });

  world('writing while offline, or while the relay is full, sends later', (w, a, b) {
    a.link.connected = false;
    w.say(a, b, 'from a tunnel');
    w.wait(5);
    expect(w.state(a, b), ChatState.sending);
    w.hub.full = true;
    a.link.connected = true;
    w.wait(5);
    expect(a.app.relayFull, isTrue);
    expect(b.texts(a), isEmpty);
    w.hub.full = false;
    w.wait(35);
    expect(b.texts(a), ['from a tunnel']);
    expect(w.state(a, b), ChatState.delivered);
  });

  world('a relay that restarts loses nothing for good', (w, a, b) {
    b.stop();
    w.say(a, b, 'still here?');
    w.done(a.app.sendMedia(a[b], MediaKind.photo, randomBytes(50000)));
    w.wait(5);
    w.hub.restart();
    a.link.connected = false;
    a.link.connected = true;
    w.wait(5);
    b.start();
    w.wait(3);
    expect(b[a].messages, hasLength(2));
    expect(b[a].last!.complete, isTrue);
    w.wait(2);
    expect(w.state(a, b), ChatState.delivered);
  });

  world('a restart between a photo and its pieces', (w, a, b) {
    // Bob hears of the photo, but the pieces are lost with the relay.
    final photo = randomBytes(90000);
    b.stop();
    w.done(a.app.sendMedia(a[b], MediaKind.photo, photo));
    w.wait(5);
    final notice = w.hub.waiting.values.last;
    w.hub.waiting.removeWhere((_, d) => d != notice);
    b.start();
    w.wait(3);
    expect(b[a].last!.complete, isFalse);
    expect(w.state(a, b), ChatState.waiting);
    w.hub.restart();
    a.link.connected = false;
    a.link.connected = true;
    w.wait(6);
    expect(b[a].messages, hasLength(1));
    expect(w.done(b.app.openMedia(b[a].last!)), photo);
    expect(w.state(a, b), ChatState.delivered);
  });

  world('lost and repeated frames', (w, a, b) {
    var n = 0;
    w.hub.drop = (_) => ++n % 3 == 0; // Said to be stored, but gone.
    for (var i = 0; i < 12; i++) {
      w.say(i.isEven ? a : b, i.isEven ? b : a, 'm$i');
      w.wait(1);
    }
    w.hub.drop = null;
    w.hub.restart();
    for (final p in [a, b]) {
      p.link.connected = false;
      p.link.connected = true;
    }
    w.wait(10);
    for (final (p, q) in [(a, b), (b, a)]) {
      expect(p.texts(q), unorderedEquals([for (var i = 0; i < 12; i++) 'm$i']));
      expect(p[q].messages.where((m) => m.mine).every((m) => m.state(w.now()) == ChatState.delivered), isTrue);
    }
    expect(w.hub.waiting, isEmpty);
  });

  world('photos and videos wait too, and stay until deleted', (w, a, b) {
    b.stop();
    final photo = randomBytes(maxPhotoBytes), video = randomBytes(1500000);
    expect(w.done(a.app.sendMedia(a[b], MediaKind.photo, photo)), SendResult.ok);
    expect(w.done(a.app.sendMedia(a[b], MediaKind.video, video)), SendResult.ok);
    w.say(a, b, 'look');
    w.wait(20);
    expect(w.state(a, b), ChatState.waiting);
    b.start();
    // Killed halfway: what was saved is not fetched again, nothing is lost.
    w.async.elapse(const Duration(milliseconds: 60));
    b.stop();
    b.start();
    w.wait(3);
    final got = b[a].messages.toList();
    expect(got.map((m) => m.kind), unorderedEquals([ChatKind.photo, ChatKind.video, ChatKind.text]));
    ChatMessage of(ChatKind k) => got.firstWhere((m) => m.kind == k);
    for (var i = 0; i < 2; i++) {
      expect(w.done(b.app.openMedia(of(ChatKind.photo))), photo);
      expect(w.done(b.app.openMedia(of(ChatKind.video))), video);
    }
    expect(w.done(a.app.openMedia(a[b].messages.first)), photo, reason: 'also what was sent');
    w.wait(2);
    expect(w.hub.waiting, isEmpty);
    // Nothing readable is stored: only frames, under a key in the chat.
    expect(b.store.media, hasLength(2));
    w.done(b.app.refuse(b[a], of(ChatKind.photo)));
    expect(b.store.media, hasLength(1));
    expect(w.done(b.app.openMedia(of(ChatKind.photo))), isNull);
    w.done(b.app.clear(b[a]));
    expect(b.store.media, isEmpty);
    expect(b[a].messages, isEmpty);
    expect(w.done(a.app.sendMedia(a[b], MediaKind.photo, Uint8List(maxPhotoBytes + 1))), SendResult.tooLong);
  });

  world('sending a photo goes on after closing the app', (w, a, b) {
    final photo = randomBytes(maxPhotoBytes);
    w.done(a.app.sendMedia(a[b], MediaKind.photo, photo));
    w.async.elapse(const Duration(milliseconds: 500));
    expect(a[b].last!.progress, inExclusiveRange(0, 1));
    w.say(a, b, 'text goes first');
    w.async.elapse(const Duration(milliseconds: 300));
    expect(b.texts(a), ['text goes first']);
    a.stop();
    a.start();
    w.wait(5);
    expect(w.done(b.app.openMedia(b[a].last!)), photo);
  });

  world('only so much may wait, and the upgrade raises it', (w, a, b) {
    b.stop();
    for (var i = 0; i < WaitLimits.free.messages; i++) {
      expect(w.say(a, b, '$i'), SendResult.ok);
    }
    expect(w.say(a, b, 'one more'), SendResult.queueFull);
    w.wait(5);
    a.app.limits = WaitLimits.plus;
    expect(w.say(a, b, 'one more'), SendResult.ok);
    w.wait(10);
    // After a day the first ones were not collected; the last still waits.
    w.wait(24 * 3600);
    final all = a[b].messages.toList();
    expect(all.first.state(w.now()), ChatState.failed);
    expect(all.last.state(w.now()), ChatState.waiting);
    expect(a.app.waiting, 1);
    w.done(a.app.resend(a[b], all.first));
    w.wait(1);
    expect(all.first.state(w.now()), ChatState.waiting);
    expect(utf8.encode('x' * maxTextBytes).length, maxTextBytes);
    expect(w.say(a, b, 'x' * maxTextBytes), SendResult.ok);
    expect(w.say(a, b, 'x' * (maxTextBytes + 1)), SendResult.tooLong);
    a.app.limits = WaitLimits.free;
    final video = randomBytes(maxVideoBytes);
    var n = 0;
    while (w.done(a.app.sendMedia(a[b], MediaKind.video, video)) == SendResult.ok) {
      n++;
    }
    expect(n, 5);
  });

  world('someone away for longer than messages wait can still talk', (w, a, b) {
    b.stop();
    w.say(a, b, 'too late');
    w.wait(5);
    w.hub.waiting.clear(); // Expired.
    w.wait(9 * 24 * 3600);
    w.say(a, b, 'in time');
    w.wait(2);
    b.start();
    w.wait(2);
    expect(b.texts(a), ['in time']);
    w.say(b, a, 'hi');
    w.wait(2);
    expect(a.texts(b), ['too late', 'in time', 'hi']);
    expect(a[b].messages.first.state(w.now()), ChatState.failed);
  });

  world('disappearing messages', (w, a, b) {
    w.done(a.app.setTimer(a[b], const Duration(hours: 1)));
    w.wait(2);
    expect(b[a].timer, const Duration(hours: 1));
    expect(b.texts(a), ['set messages to disappear 1 hour after they are read']);
    w.say(a, b, 'secret');
    w.done(b.app.sendMedia(b[a], MediaKind.photo, randomBytes(9000)));
    w.wait(2 * 3600);
    // Not read: Bob still has it. Ann's copy went after it arrived.
    expect(b.texts(a), contains('secret'));
    expect(a.texts(b), isNot(contains('secret')));
    b.app.markRead(b[a]);
    a.app.markRead(a[b]);
    w.wait(1800);
    expect(b.texts(a), contains('secret'));
    b.stop();
    w.wait(3600);
    b.start();
    expect(b[a].messages, isEmpty, reason: 'also while closed');
    expect(a[b].messages, isEmpty);
    expect(a.store.media, isEmpty);
    expect(b.store.media, isEmpty);
    w.done(b.app.setTimer(b[a], Duration.zero));
    w.say(b, a, 'stays');
    w.wait(48 * 3600);
    expect(a.texts(b), ['turned off disappearing messages', 'stays']);
    expect(Threads.spell(const Duration(days: 7)), '1 week');
    expect(Threads.spell(const Duration(minutes: 5)), '5 minutes');
  });

  world('a group works with people away who never met', (w, a, b) {
    final c = w.phone('cy');
    w.pair(a, c);
    b.stop();
    c.stop();
    final g = w.done(a.app.group(['bob', 'cy']))!;
    w.done(a.app.sendText(g, 'dinner?'));
    w.wait(2);
    b.start();
    w.wait(2);
    Thread of(Phone p) => p.app[g.id]!;
    expect([for (final m in of(b).messages) m.text], ['added you to a group', 'dinner?']);
    expect(of(b).peers.map((p) => p.contact), ['ann', null]);
    w.done(b.app.sendText(of(b), 'yes'));
    w.wait(2);
    expect(of(b).last!.state(w.now()), ChatState.waiting, reason: 'Cy is away');
    // Ann is not needed for Bob and Cy to talk.
    a.stop();
    c.start();
    w.wait(2);
    expect([for (final m in of(c).messages) m.text], containsAll(['dinner?', 'yes']));
    final photo = randomBytes(30000);
    w.done(c.app.sendMedia(of(c), MediaKind.photo, photo));
    expect(c.app.canSend(of(c), MediaKind.video), isFalse);
    w.wait(3);
    expect(w.done(b.app.openMedia(of(b).last!)), photo);
    a.start();
    w.wait(3);
    expect(w.done(a.app.openMedia(of(a).last!)), photo);
    w.wait(2);
    expect(of(c).last!.state(w.now()), ChatState.delivered);
    // Nothing of the group shows up in the chats between two.
    expect(a[b].messages, isEmpty);
    expect(a[b].all, isEmpty, reason: 'the invitation is gone too');

    w.done(b.app.remove(of(b)));
    expect(b.app.list.any((t) => t.isGroup), isFalse);
    w.wait(3);
    expect(b.app[g.id], isNull);
    expect(of(a).last!.text, 'left');
    w.done(a.app.sendText(of(a), 'only cy now'));
    w.wait(2);
    expect(of(a).last!.state(w.now()), ChatState.delivered);
    expect(of(c).last!.text, 'only cy now');
    expect(w.hub.waiting, isEmpty);
    c.stop();
  });

  world('someone removed cannot be heard, nor a stranger', (w, a, b) {
    w.done(b.app.remove(b[a]));
    w.say(a, b, 'hello?');
    w.wait(5);
    expect(b.app.list, isEmpty);
    expect(b.store.chats, isEmpty);
    expect(w.state(a, b), ChatState.waiting);
    // Rubbish in a mailbox is thrown away and changes nothing.
    final box = b.store.chats;
    expect(box, isEmpty);
    for (final id in a[b].peers.single.inboxes(w.now())) {
      b.link.store(id, randomBytes(frameBytes), week: false);
    }
    w.wait(2);
    expect(a[b].messages, hasLength(1));
    expect(w.hub.waiting, hasLength(1), reason: 'only the one for Bob');
  });

  world('a relay that cannot hold messages is noticed', (w, a, b) {
    a.stop();
    final old = _OldRelay(), app = Threads(old, a.store, now: w.now);
    unawaited(app.open());
    w.wait(60);
    expect(app.relayTooOld, isTrue);
    expect(old.asked, 3, reason: 'and then left in peace');
    expect(old.isOnline, isTrue);
    unawaited(app.dispose());
  });

  world('screenshots are reported', (w, a, b) {
    w.done(b.app.reportScreenshot(b[a]));
    w.wait(2);
    expect(a.texts(b), ['took a screenshot']);
    expect(a[b].last!.mine, isFalse);
    expect(a[b].unread, 0);
  });

  test('a ratchet that is saved after every step carries on', () {
    final s = randomBytes(32);
    var a = Ratchet.fromSecret(s, 0), b = Ratchet.fromSecret(s, 1);
    Ratchet again(Ratchet r) =>
        Ratchet.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
    final early = b.seal(utf8.encode('first')); // Without its turn.
    for (var i = 0; i < 6; i++) {
      final f = a.seal(Uint8List.fromList([i]));
      a = again(a);
      expect(b.open(f), [i]);
      b = again(b);
      expect(() => b.open(f), throwsA(anything));
      if (i == 0) expect(utf8.decode(a.open(early)), 'first');
      expect(a.open(b.seal(Uint8List.fromList([9]))), [9]);
      a = again(a);
      b = again(b);
    }
    expect(a.step, 12);
    // A long gap, from messages nobody collected.
    late Uint8List last;
    for (var i = 0; i < 1500; i++) {
      last = a.seal(Uint8List.fromList([1]));
    }
    expect(b.open(last), [1]);
  });

  group('files', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('instantchat'));
    tearDown(() => dir.existsSync() ? dir.deleteSync(recursive: true) : null);

    test('hold nothing readable, and only the right key opens them', () async {
      final key = randomBytes(32), s = FileThreadStore(dir, key);
      await s.load();
      await s.save('friend', utf8.encode('meet me at nine'));
      await s.save('friend', utf8.encode('meet me at ten'));
      await s.writeFrames('ab', {2: Uint8List(frameBytes)..[5] = 3});
      await s.writeFrames('ab', {0: Uint8List(frameBytes)..[0] = 7});
      final f = (await s.readFrames('ab'))!;
      expect((f.length, f[0], f[2 * frameBytes + 5]), (3 * frameBytes, 7, 3));
      final files = dir.listSync().whereType<File>().toList();
      expect(files, hasLength(2));
      for (final f in files) {
        expect(f.path, isNot(contains('friend')));
        expect(latin1.decode(f.readAsBytesSync()), isNot(contains('meet')));
      }
      File('${dir.path}/c1.new').writeAsStringSync('half');
      final again = FileThreadStore(dir, key);
      wipe(key); // The vault was locked; the store has its own copy.
      expect(utf8.decode((await again.load()).single), 'meet me at ten');
      expect(dir.listSync(), hasLength(2));
      expect(await again.listMedia(), {'ab'});
      await again.deleteMedia('ab');
      await again.delete('friend');
      expect(dir.listSync(), isEmpty);
      await FileThreadStore.clear(dir);
      expect(dir.existsSync(), isFalse);
    });

    test('a chat closed at any moment is whole when opened', () async {
      final hub = LoopbackHub(), key = randomBytes(32), secret = randomBytes(32);
      final other = Threads(hub.connect(), MemoryThreadStore());
      await other.open();
      final to = await other.add('me', Uint8List.fromList(secret), 1);
      var first = true;
      for (var i = 0; i < 12; i++) {
        final link = hub.connect();
        final app = Threads(link, FileThreadStore(dir, key));
        await app.open();
        if (first) await app.add('you', secret, 0);
        first = false;
        final t = app['you']!;
        await other.sendText(to, 'to $i');
        await app.sendText(t, 'from $i');
        await Future<void>.delayed(Duration(milliseconds: i * 13));
        await app.dispose();
        await link.close();
      }
      final app = Threads(hub.connect(), FileThreadStore(dir, key));
      await app.open();
      await Future<void>.delayed(const Duration(seconds: 2));
      for (final (t, who) in [(app['you']!, 'mine'), (to, 'theirs')]) {
        final all = [for (final m in t.messages) m.text];
        expect(all.toSet(), hasLength(24), reason: '$who: $all');
        expect(all, hasLength(24));
      }
      await app.dispose();
      await other.dispose();
    });
  });
}
