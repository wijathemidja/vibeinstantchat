import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_core/src/media.dart' show pieceBytes;
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';
import 'package:test/test.dart';

void main() {
  late LoopbackHub hub;
  late DateTime Function() now;

  void sec(FakeAsync t, int s) => t.elapse(Duration(seconds: s));
  Media media(Messenger m) => m.conversation!.messages.last.media!;

  void run(void Function(FakeAsync t, Messenger a, Messenger b) body) =>
      fakeAsync((t) {
        now = () => DateTime.utc(2027).add(t.elapsed);
        hub = LoopbackHub();
        final secret = randomBytes(32);
        final a = Messenger(hub.connect(), now: now)
          ..setContacts({'b': PairKeys(secret, 0)});
        final b = Messenger(hub.connect(), now: now)
          ..setContacts({'a': PairKeys(secret, 1)});
        a.call('b');
        sec(t, 1);
        b.accept();
        sec(t, 1);
        body(t, a, b);
        a.dispose();
        b.dispose();
        t.flushMicrotasks();
      });

  test('a photo can be opened again and again, on both phones', () {
    run((t, a, b) {
      final photo = randomBytes(200000);
      expect(a.conversation!.sendMedia(MediaKind.photo, photo), isTrue);
      expect(a.conversation!.sendMedia(MediaKind.photo, photo), isFalse,
          reason: 'one at a time');
      expect(a.conversation!.openMedia(a.conversation!.messages.last), isNull,
          reason: 'still on its way');
      sec(t, 4);
      expect(media(a).state, MediaState.ready);
      expect(media(b).state, MediaState.ready);
      expect(media(b).checked, isFalse, reason: 'has to be checked first');
      sec(t, 600);
      for (final m in [a, b, b]) {
        expect(m.conversation!.openMedia(m.conversation!.messages.last), photo);
      }
      expect(media(b).seen, isTrue);
    });
  });

  test('one that was blocked is wiped for good', () {
    run((t, a, b) {
      a.conversation!.sendMedia(MediaKind.photo, randomBytes(9000));
      sec(t, 2);
      final bytes = media(b).bytes!;
      b.conversation!.remove(media(b));
      expect(bytes.every((x) => x == 0), isTrue);
      expect(media(b).state, MediaState.gone);
      expect(b.conversation!.openMedia(b.conversation!.messages.last), isNull);
    });
  });

  test('the oldest make room for new ones', () {
    run((t, a, b) {
      const each = 4000000;
      for (var i = 0; i < 18; i++) {
        expect(a.conversation!.sendMedia(MediaKind.video, randomBytes(each)), isTrue);
        sec(t, 40);
      }
      for (final m in [a, b]) {
        final states = [for (final x in m.conversation!.messages) x.media!.state];
        expect(states.first, MediaState.gone);
        expect(states.last, MediaState.ready);
        final kept = m.conversation!.messages.fold(0, (n, x) => n + (x.media!.bytes?.length ?? 0));
        expect(kept, inInclusiveRange(maxKeptBytes - 2 * each, maxKeptBytes));
      }
    });
  });

  test('a full-size video survives a bad connection, within the rate limit',
      () {
    run((t, a, b) {
      final random = Random(3), video = randomBytes(maxVideoBytes);
      final perSecond = <int, int>{};
      hub.drop = (_) {
        perSecond.update(t.elapsed.inSeconds, (n) => n + 1, ifAbsent: () => 1);
        return random.nextInt(8) == 0;
      };
      expect(a.conversation!.sendMedia(MediaKind.video, video), isTrue);
      a.conversation!.sendText('text still gets through');
      sec(t, 1);
      var took = 1;
      while (media(b).state == MediaState.moving && took < 180) {
        sec(t, 1);
        took++;
      }
      expect(media(b).bytes, video);
      expect(took, lessThan(60));
      // Both phones together; the relay allows 40 from each.
      expect(perSecond.values.reduce(max), lessThan(40));
    });
  });

  test('gives up when nothing gets through', () {
    run((t, a, b) {
      a.conversation!.sendMedia(MediaKind.photo, randomBytes(300000));
      sec(t, 1);
      final got = media(b);
      hub.drop = (_) => true;
      sec(t, 47);
      expect(media(a).state, MediaState.failed);
      expect(got.state, MediaState.failed);
      expect(got.bytes, isNull);
    });
  });

  test('ending the conversation wipes everything at once', () {
    run((t, a, b) {
      a.conversation!.sendMedia(MediaKind.photo, randomBytes(9000));
      sec(t, 2);
      final bytes = media(b).bytes!;
      a.conversation!.sendMedia(MediaKind.video, randomBytes(900000));
      sec(t, 1);
      a.hangUp();
      sec(t, 1);
      expect(bytes.every((x) => x == 0), isTrue);
      expect(b.state, CallState.idle);
    });
  });

  test('refuses what is too large or empty', () {
    run((t, a, b) {
      final c = a.conversation!;
      expect(c.sendMedia(MediaKind.photo, Uint8List(maxPhotoBytes + 1)), isFalse);
      expect(c.sendMedia(MediaKind.video, Uint8List(0)), isFalse);
      // Sizes at the edges of a piece.
      for (final n in [1, pieceBytes - 1, pieceBytes, pieceBytes + 1]) {
        final x = randomBytes(n);
        expect(c.sendMedia(MediaKind.photo, x), isTrue);
        sec(t, 1);
        expect(media(b).bytes, x);
      }
    });
  });

  test('a group shares photos through the host, but no videos', () {
    fakeAsync((t) {
      now = () => DateTime.utc(2027).add(t.elapsed);
      final hub = LoopbackHub(), names = ['x', 'y', 'z'];
      final host = Messenger(hub.connect(), now: now);
      final guests = <Messenger>[], keys = <String, PairKeys>{};
      for (final n in names) {
        final s = randomBytes(32);
        keys[n] = PairKeys(s, 0);
        guests.add(Messenger(hub.connect(), now: now)
          ..setContacts({'host': PairKeys(s, 1)}));
      }
      host
        ..setContacts(keys)
        ..callGroup(names);
      sec(t, 1);
      for (final g in guests) {
        g.accept();
      }
      sec(t, 2);
      final photo = randomBytes(150000);
      final c = guests[0].conversation!;
      expect(c.sendMedia(MediaKind.video, photo), isFalse);
      expect(c.sendMedia(MediaKind.photo, photo), isTrue);
      sec(t, 12);
      expect(media(guests[0]).state, MediaState.ready);
      for (final m in [host, guests[1], guests[2]]) {
        final got = m.conversation!.messages.last;
        expect(got.seat, c.mySeat);
        expect(m.conversation!.openMedia(got), photo);
      }
      expect(host.conversation!.sendMedia(MediaKind.photo, photo), isTrue);
      sec(t, 12);
      for (final g in guests) {
        expect(g.conversation!.messages.last.seat, 0);
        expect(media(g).bytes, photo);
      }
      for (final m in [host, ...guests]) {
        m.dispose();
      }
      t.flushMicrotasks();
    });
  });
}
