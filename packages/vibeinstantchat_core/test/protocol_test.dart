import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';
import 'package:test/test.dart';

class Pipe implements PairingLink {
  Pipe(this._in, this._out);
  final StreamIterator<Uint8List> _in;
  final StreamSink<Uint8List> _out;
  static (Pipe, Pipe) pair() {
    final a = StreamController<Uint8List>(), b = StreamController<Uint8List>();
    return (
      Pipe(StreamIterator(a.stream), b.sink),
      Pipe(StreamIterator(b.stream), a.sink)
    );
  }

  @override
  Future<void> send(Uint8List m) async => _out.add(m);
  @override
  Future<Uint8List> receive() async {
    await _in.moveNext();
    return _in.current;
  }
}

Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));
String t(Uint8List m) => utf8.decode(m);

(Ratchet, Ratchet) ratchets() {
  final root = randomBytes(32), i = kemKeyPair(), r = kemKeyPair();
  return (
    Ratchet(root: root, initiator: true, mine: i, peerPublicKey: r.publicKey),
    Ratchet(root: root, initiator: false, mine: r, peerPublicKey: i.publicKey),
  );
}

final rejects = throwsA(isA<Exception>());

void main() {
  group('pairing', () {
    test('both phones get the same secret and code', () async {
      final (x, y) = Pipe.pair();
      final r = await Future.wait([Pairing.initiate(x), Pairing.respond(y)]);
      expect(r[0].secret, r[1].secret);
      expect(r[0].code, r[1].code);
      expect(r[0].code, matches(RegExp(r'^\d{6}$')));
      expect({r[0].role, r[1].role}, {0, 1});
    });

    test('a man in the middle gives different codes', () async {
      final (a, m1) = Pipe.pair();
      final (m2, c) = Pipe.pair();
      final r = await Future.wait([
        Pairing.initiate(a),
        Pairing.respond(m1),
        Pairing.initiate(m2),
        Pairing.respond(c),
      ]);
      expect(r[0].secret, isNot(r[3].secret));
      expect(r[0].code, isNot(r[3].code)); // Fails 1 time in a million.
    });

    test('swapping the revealed nonce is detected', () async {
      final (x, y) = Pipe.pair();
      final result = expectLater(Pairing.respond(y), rejects);
      await x.send(Uint8List(kemPublicKeyBytes + 32));
      await x.receive();
      await x.send(randomBytes(32));
      await result;
    });
  });

  group('ratchet', () {
    test('delivers in both directions and rotates keys', () {
      final (i, r) = ratchets();
      for (var n = 0; n < 20; n++) {
        expect(t(r.open(i.seal(b('i$n')))), 'i$n');
        expect(t(i.open(r.seal(b('r$n')))), 'r$n');
      }
      expect(i.step, 40);
    });

    test('responder can speak first, and both can speak at once', () {
      final (i, r) = ratchets();
      expect(t(i.open(r.seal(b('first')))), 'first');
      final x = i.seal(b('x')), y = r.seal(b('y'));
      expect(t(r.open(x)), 'x');
      expect(t(i.open(y)), 'y');
      expect(t(i.open(r.seal(b('z')))), 'z');
    });

    test('survives lost frames, including ones that rotate keys', () {
      final (i, r) = ratchets();
      i.seal(b('lost'));
      i.seal(b('lost'));
      expect(t(r.open(i.seal(b('a')))), 'a');
      r.seal(b('lost'));
      expect(t(i.open(r.seal(b('b')))), 'b');
      expect(t(r.open(i.seal(b('c')))), 'c');
    });

    test('rejects replays and tampering without losing state', () {
      final (i, r) = ratchets();
      final f = i.seal(b('a'));
      for (final at in [0, 30, 2000, 5000, frameBytes - 1]) {
        final bad = Uint8List.fromList(f)..[at] ^= 1;
        expect(() => r.open(bad), rejects);
      }
      expect(t(r.open(f)), 'a');
      expect(() => r.open(f), rejects);
      expect(t(r.open(i.seal(b('b')))), 'b');
    });

    test('a frame that fails after rotating keys leaves them usable', () {
      final (i, r) = ratchets();
      final good = i.seal(b('one'));
      final bad = Uint8List.fromList(good)..[good.length - 1] ^= 1;
      for (var n = 0; n < 3; n++) {
        expect(() => r.open(bad), rejects);
      }
      expect(t(r.open(good)), 'one');
      final skipped = i.seal(b('two')), third = i.seal(b('three'));
      expect(() => r.open(Uint8List.fromList(third)..[third.length - 1] ^= 1), rejects);
      expect(t(r.open(third)), 'three');
      expect(() => r.open(skipped), rejects);
      expect(t(i.open(r.seal(b('back')))), 'back');
    });

    test('every frame is the same size', () {
      final (i, _) = ratchets();
      expect(i.seal(Uint8List(0)).length, frameBytes);
      expect(i.seal(Uint8List(maxPayloadBytes)).length, frameBytes);
      expect(() => i.seal(Uint8List(maxPayloadBytes + 1)), rejects);
    });

    test('is unusable after dispose', () {
      final (i, r) = ratchets();
      final f = i.seal(b('a'));
      r.dispose();
      expect(() => r.open(f), rejects);
    });
  });

  test('a Bluetooth link does not store endless messages', () async {
    final link = PacketLink((_) async {}, 20);
    for (var i = 0; i < 100; i++) {
      link.onPacket(Uint8List.fromList([0, 1, i]));
    }
    for (var i = 0; i < PacketLink.maxWaiting; i++) {
      expect(await link.receive(), [i]);
    }
    await expectLater(link.receive(), rejects);
  });

  test('mailbox ids rotate and tolerate clock skew', () {
    final s = MailboxSchedule(randomBytes(32), const Duration(minutes: 1));
    final now = DateTime.utc(2027);
    final later = now.add(const Duration(minutes: 1));
    expect(s.current(now), isNot(s.current(later)));
    expect(s.listening(now).map(mailboxKey), contains(mailboxKey(s.current(later))));
  });

  test('quota resets daily and ignores a clock set back', () {
    final q = Quota(), day = DateTime(2027, 1, 2);
    for (var i = 0; i < 100; i++) {
      expect(q.take(day), isTrue);
    }
    expect(q.take(day), isFalse);
    expect(q.take(DateTime(2027, 1, 1)), isFalse);
    q.upgrades = 1;
    expect(q.remaining(day), 100);
    expect(q.remaining(DateTime(2027, 1, 3)), 200);
  });
}
