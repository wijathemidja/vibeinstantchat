import 'dart:math';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_core/src/util.dart';
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';
import 'package:test/test.dart';

void main() {
  late LoopbackHub hub;
  late Messenger a, b;
  late Uint8List pairSecret;

  void run(void Function(FakeAsync t) body) => fakeAsync((t) {
        final start = DateTime.utc(2027);
        DateTime now() => start.add(t.elapsed);
        final secret = pairSecret = randomBytes(32);
        hub = LoopbackHub();
        a = Messenger(hub.connect(), now: now)
          ..setContacts({'b': PairKeys(secret, 0)});
        b = Messenger(hub.connect(), now: now)
          ..setContacts({'a': PairKeys(secret, 1)});
        body(t);
        a.dispose();
        b.dispose();
        t.flushMicrotasks();
      });
  void sec(FakeAsync t, int s) => t.elapse(Duration(seconds: s));

  void connect(FakeAsync t) {
    expect(a.call('b'), isTrue);
    sec(t, 1);
    expect(b.state, CallState.incoming);
    expect(b.peer, 'a');
    b.accept();
    sec(t, 1);
    expect(a.state, CallState.live);
    expect(b.state, CallState.live);
  }

  List<String> texts(Messenger m) =>
      [for (final x in m.conversation!.messages) x.text];

  test('ring, accept, chat, and messages stay until the end', () {
    run((t) {
      connect(t);
      expect(a.conversation!.accent, b.conversation!.accent);
      expect(a.conversation!.sendText('hi'), isTrue);
      sec(t, 1);
      expect(b.conversation!.sendText('yo'), isTrue);
      sec(t, 1);
      expect(texts(a), ['hi', 'yo']);
      expect(texts(b), ['hi', 'yo']);
      sec(t, 3600);
      expect(texts(a), ['hi', 'yo']);
      expect(texts(b), ['hi', 'yo']);
      expect(a.state, CallState.live);
      final c = b.conversation!;
      a.hangUp();
      sec(t, 1);
      expect(c.messages, isEmpty);
    });
  });

  test('keys keep rotating while nobody types', () {
    run((t) {
      connect(t);
      final before = a.conversation!.keyRotations;
      sec(t, 300);
      expect(a.state, CallState.live);
      expect(a.conversation!.keyRotations, greaterThan(before + 10));
    });
  });

  test('ending on one phone ends and clears both', () {
    run((t) {
      connect(t);
      final c = b.conversation!;
      a.conversation!.sendText('secret');
      sec(t, 1);
      expect(c.messages, hasLength(1));
      a.hangUp();
      sec(t, 1);
      expect(a.state, CallState.idle);
      expect(b.state, CallState.idle);
      expect(c.messages, isEmpty);
    });
  });

  test('decline and cancel', () {
    run((t) {
      a.call('b');
      sec(t, 1);
      b.hangUp();
      sec(t, 1);
      expect(a.state, CallState.idle);
      b.call('a');
      sec(t, 1);
      expect(a.state, CallState.incoming);
      b.hangUp();
      sec(t, 1);
      expect(a.state, CallState.idle);
    });
  });

  test('unanswered ring gives up', () {
    run((t) {
      a.call('b');
      sec(t, 122);
      expect(a.state, CallState.idle);
      sec(t, 122);
      expect(b.state, CallState.idle);
    });
  });

  test('both ringing at once connects', () {
    run((t) {
      a.call('b');
      b.call('a');
      sec(t, 6);
      expect(a.state, CallState.live);
      expect(b.state, CallState.live);
    });
  });

  test('connects on a relay that loses every third frame', () {
    run((t) {
      var n = 0;
      hub.drop = (_) => ++n % 3 == 0;
      a.call('b');
      sec(t, 9);
      b.accept();
      sec(t, 25);
      expect(a.state, CallState.live);
      expect(b.state, CallState.live);
    });
  });

  test('a silent peer ends the conversation', () {
    run((t) {
      connect(t);
      hub.drop = (_) => true;
      sec(t, 65);
      expect(a.state, CallState.idle);
    });
  });

  test('replaying recorded traffic does nothing', () {
    run((t) {
      final seen = <Delivery>[];
      hub.drop = (d) {
        seen.add(d);
        return false;
      };
      connect(t);
      a.conversation!.sendText('once');
      sec(t, 1);
      final evil = hub.connect();
      for (final d in seen.toList()) {
        evil.publish(_id(d.mailbox), d.frame);
      }
      sec(t, 1);
      expect(texts(b), ['once']);
      a.hangUp();
      sec(t, 1);
      for (final d in seen.toList()) {
        evil.publish(_id(d.mailbox), d.frame);
      }
      sec(t, 1);
      expect(b.state, CallState.idle);
    });
  });

  test('a listener can accept or hang up from inside a change', () {
    run((t) {
      b.changes.listen((_) {
        if (b.state == CallState.incoming) b.accept();
      });
      a.changes.listen((_) {
        if (a.state == CallState.live) a.hangUp();
      });
      a.call('b');
      sec(t, 3);
      expect(a.state, CallState.idle);
      expect(b.state, CallState.idle);
    });
  });

  test('ringing asks the relay to notify, once, on a daily id', () {
    run((t) {
      a.call('b');
      sec(t, 10);
      expect(hub.bells, hasLength(1));
      final mine = PairKeys(pairSecret, 1)
          .bellsToRegister(DateTime.utc(2027))
          .map(mailboxKey);
      expect(mine, contains(hub.bells.single));
      expect(mine.toSet(), hasLength(bellDays + 2));
    });
  });

  group('group chat', () {
    late Messenger host, x, y;

    void group(void Function(FakeAsync t) body) => fakeAsync((t) {
          final start = DateTime.utc(2027);
          DateTime now() => start.add(t.elapsed);
          final sx = randomBytes(32), sy = randomBytes(32);
          hub = LoopbackHub();
          host = Messenger(hub.connect(), now: now)
            ..setContacts({'x': PairKeys(sx, 0), 'y': PairKeys(sy, 1)});
          x = Messenger(hub.connect(), now: now)
            ..setContacts({'h': PairKeys(sx, 1)});
          y = Messenger(hub.connect(), now: now)
            ..setContacts({'h': PairKeys(sy, 0)});
          expect(host.callGroup(['x', 'y']), isTrue);
          sec(t, 1);
          body(t);
          for (final m in [host, x, y]) {
            m.dispose();
          }
          t.flushMicrotasks();
        });

    void everyone(FakeAsync t) {
      expect(x.isGroup, isTrue);
      x.accept();
      sec(t, 1);
      y.accept();
      sec(t, 1);
      for (final m in [host, x, y]) {
        expect(m.state, CallState.live);
      }
    }

    test('people who never met can talk, and seats agree', () {
      group((t) {
        everyone(t);
        expect(host.conversation!.others, [1, 2]);
        expect(x.conversation!.others, [0, 2]);
        expect(y.conversation!.others, [0, 1]);
        expect(host.conversation!.contactAt(2), 'y');
        expect(y.conversation!.contactAt(1), isNull);
        expect(x.conversation!.accent, host.conversation!.accent);
        expect(y.conversation!.accent, host.conversation!.accent);
        x.conversation!.sendText('from x');
        sec(t, 1);
        y.conversation!.sendText('from y');
        sec(t, 1);
        host.conversation!.sendText('from host');
        sec(t, 1);
        for (final m in [host, x, y]) {
          expect(texts(m), ['from x', 'from y', 'from host']);
          expect([for (final q in m.conversation!.messages) q.seat], [1, 2, 0]);
        }
        sec(t, 600);
        expect(texts(y), hasLength(3));
      });
    });

    test('one person leaving or declining does not end it', () {
      group((t) {
        everyone(t);
        x.hangUp();
        sec(t, 1);
        expect(host.state, CallState.live);
        expect(y.conversation!.others, [0]);
        expect(host.conversation!.messages.single.notice, isTrue);
        y.hangUp();
        sec(t, 1);
        expect(host.state, CallState.idle);
      });
      group((t) {
        x.hangUp();
        sec(t, 1);
        expect(host.ringing, ['y']);
        y.accept();
        sec(t, 1);
        expect(host.state, CallState.live);
      });
    });

    test('someone can join late, even after the first person left', () {
      group((t) {
        x.accept();
        sec(t, 1);
        x.hangUp();
        sec(t, 5);
        expect(host.state, CallState.live);
        y.accept();
        sec(t, 1);
        expect(host.conversation!.others, [2]);
        host.conversation!.sendText('hi');
        sec(t, 1);
        expect(texts(y), ['hi']);
      });
    });

    test('ends for everyone when the host leaves', () {
      group((t) {
        everyone(t);
        host.hangUp();
        sec(t, 1);
        expect(x.state, CallState.idle);
        expect(y.state, CallState.idle);
      });
    });

    test('closes when nobody answers', () {
      group((t) {
        sec(t, 125);
        expect(host.state, CallState.idle);
      });
    });
  });

  group('changing secrets', () {
    /// Two phones that save new secrets like the app does. [lose] makes one
    /// forget to, as if it crashed at the worst moment.
    void phones(
        void Function(FakeAsync t, List<Contact> c, List<Messenger> m,
                Set<int> lose)
            body) {
      fakeAsync((t) {
        final hub = LoopbackHub(), secret = randomBytes(32);
        DateTime now() => DateTime.utc(2027).add(t.elapsed);
        final lose = <int>{}, m = <Messenger>[];
        final c = [
          for (final role in [0, 1])
            Contact(
                id: 'c',
                secret: Uint8List.fromList(secret),
                role: role,
                avatar: '')
        ];
        for (final i in [0, 1]) {
          m.add(Messenger(hub.connect(), now: now,
              onNewSecret: (_, used, next) {
            if (lose.contains(i)) return;
            c[i].rotate(used, next);
            m[i].setContacts({'c': c[i].keys});
          })
            ..setContacts({'c': c[i].keys}));
        }
        body(t, c, m, lose);
        for (final x in m) {
          x.dispose();
        }
        t.flushMicrotasks();
      });
    }

    void talk(FakeAsync t, Messenger from, Messenger to) {
      expect(from.call('c'), isTrue);
      sec(t, 1);
      expect(to.state, CallState.incoming);
      to.accept();
      sec(t, 1);
      expect(from.state, CallState.live);
      expect(to.state, CallState.live);
      from.conversation!.sendText('hi');
      sec(t, 1);
      expect(texts(to), ['hi']);
      from.hangUp();
      sec(t, 1);
      expect(to.state, CallState.idle);
    }

    test('an old secret is useless after two conversations', () {
      phones((t, c, m, _) {
        final first = base64.encode(c[0].secret);
        talk(t, m[0], m[1]);
        expect(c[0].secret, c[1].secret);
        expect(base64.encode(c[0].secret), isNot(first));
        talk(t, m[1], m[0]);
        for (final x in c) {
          expect(base64.encode(x.secret), isNot(first));
          expect(base64.encode(x.previous!), isNot(first));
        }
      });
    });

    test('phones never lose each other, whoever fails to save', () {
      final random = Random(7);
      phones((t, c, m, lose) {
        for (var i = 0; i < 60; i++) {
          lose
            ..clear()
            ..addAll([if (random.nextInt(3) == 0) 0, if (random.nextInt(3) == 0) 1]);
          final a = random.nextInt(2);
          talk(t, m[a], m[1 - a]);
        }
      });
    });

    test('declining works when both secrets are known', () {
      phones((t, c, m, _) {
        talk(t, m[0], m[1]);
        m[0].call('c');
        sec(t, 1);
        m[1].hangUp();
        sec(t, 10);
        expect(m[0].state, CallState.idle);
        expect(m[1].state, CallState.idle);
      });
    });
  });

  test('a broken key from their app ends the call instead of crashing', () {
    run((t) {
      final keys = PairKeys(pairSecret, 0), now = DateTime.utc(2027);
      final plain = concat([
        randomBytes(16), u64(now.millisecondsSinceEpoch), [0],
        Uint8List(kemPublicKeyBytes)..fillRange(0, kemPublicKeyBytes, 255),
      ]);
      hub.connect().publish(
          keys.outgoing.current(now),
          sealBox(keys.ringKey(0),
              pad(plain, frameBytes - nonceBytes - macBytes), Uint8List(0)));
      sec(t, 1);
      expect(b.state, CallState.incoming);
      b.accept();
      expect(b.state, CallState.idle);
      connect(t);
    });
  });

  test('flooding a chat does not fill up memory', () {
    run((t) {
      connect(t);
      for (var i = 0; i < maxMessages + 50; i++) {
        a.conversation!.sendText('$i');
      }
      sec(t, 1);
      expect(texts(b), hasLength(maxMessages));
      expect(texts(b).last, '${maxMessages + 49}');
    });
  });

  test('removing a contact stops their rings', () {
    run((t) {
      b.setContacts({});
      a.call('b');
      sec(t, 5);
      expect(b.state, CallState.idle);
    });
  });
}

Uint8List _id(String k) => base64Decode(k);
