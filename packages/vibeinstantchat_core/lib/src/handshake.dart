import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'mailbox.dart';
import 'ratchet.dart';
import 'transport.dart';
import 'util.dart';

const _plain = frameBytes - nonceBytes - macBytes;
const ringPeriod = Duration(minutes: 15);
const conversationPeriod = Duration(minutes: 1);
const bellPeriod = Duration(days: 1);

/// How long notifications keep working without opening the app.
const bellDays = 30;

/// Keys two paired phones share for finding and ringing each other.
///
/// The secret is replaced after every conversation. If only one phone finished
/// that step, the other still knows the one before, so each keeps [previous]
/// too: both always hold at least the secret of their last conversation.
class PairKeys {
  PairKeys(this.secret, this.role, {this.previous});
  final Uint8List secret;
  final int role;
  final PairKeys? previous;

  /// Newest first.
  List<PairKeys> get all => [this, ?previous];

  MailboxSchedule ringMailbox(int recipientRole) => MailboxSchedule(
      kdf(secret, 'ring-mailbox', [[recipientRole]]), ringPeriod);
  MailboxSchedule get incoming => ringMailbox(role);
  MailboxSchedule get outgoing => ringMailbox(1 - role);

  /// Used only to ask the relay for a push notification. It changes daily, not
  /// every 15 minutes, because a closed app has to register it in advance.
  MailboxSchedule _bell(int recipientRole) => MailboxSchedule(
      kdf(secret, 'bell', [[recipientRole]]), bellPeriod);
  MailboxSchedule get outgoingBell => _bell(1 - role);
  List<Uint8List> bellsToRegister(DateTime now) => [
        for (final k in all)
          for (var i = -1; i <= bellDays; i++)
            k._bell(role).idFor(k._bell(role).epoch(now) + i)
      ];

  Uint8List ringKey(int senderRole) => kdf(secret, 'ring-key', [[senderRole]]);
  Uint8List replyKey(Uint8List convId, int senderRole) =>
      kdf(secret, 'reply-key', [convId, [senderRole]]);
  MailboxSchedule replyMailbox(Uint8List convId, int recipientRole) =>
      MailboxSchedule(kdf(secret, 'reply-mailbox', [convId, [recipientRole]]),
          conversationPeriod);
}

/// Everything a live conversation needs. Exists only in memory.
class SessionKeys {
  SessionKeys._(Uint8List root, bool initiator, KemKeyPair mine, Uint8List peer)
      : ratchet = Ratchet(
            root: root,
            initiator: initiator,
            mine: mine,
            peerPublicKey: peer),
        incoming = MailboxSchedule(
            kdf(root, initiator ? 'mailbox-i' : 'mailbox-r'),
            conversationPeriod),
        outgoing = MailboxSchedule(
            kdf(root, initiator ? 'mailbox-r' : 'mailbox-i'),
            conversationPeriod),
        nextSecret = kdf(root, 'next-pair-secret'),
        accent = ByteData.sublistView(kdf(root, 'accent')).getUint32(0) {
    wipe(root);
  }
  final Ratchet ratchet;
  final MailboxSchedule incoming, outgoing;

  /// Replaces the pair secret. Needs both the old one and the fresh ML-KEM
  /// secrets of this conversation.
  final Uint8List nextSecret;

  /// Same on both phones; restyles avatars for each conversation.
  final int accent;
}

class Ring {
  Ring(this.convId, this.time, this.group, this.publicKey);
  final Uint8List convId;
  final int time;
  final bool group;
  final Uint8List publicKey;

  static Ring? tryOpen(PairKeys k, Uint8List frame) {
    try {
      final m = unpad(openBox(k.ringKey(1 - k.role), frame, emptyBytes));
      if (m.length != 25 + kemPublicKeyBytes) return null;
      return Ring(
          Uint8List.fromList(Uint8List.sublistView(m, 0, 16)),
          ByteData.sublistView(m).getUint64(16),
          m[24] == 1,
          Uint8List.fromList(Uint8List.sublistView(m, 25)));
    } on Exception {
      return null;
    }
  }
}

Uint8List _root(PairKeys k, Uint8List convId, Uint8List pkI, Uint8List ct1,
    Uint8List pkR, Uint8List ct2, Uint8List ss1, Uint8List ss2) {
  final h = blake2b(concat([convId, pkI, ct1, pkR, ct2]));
  // Needs both fresh KEM secrets and the secret exchanged in person.
  final r = kdf(k.secret, 'conversation', [ss1, ss2, h]);
  wipe(ss1);
  wipe(ss2);
  return r;
}

/// The phone that asks for a conversation. It asks under every secret the other
/// phone might hold, and the answer shows which one it is.
class Caller {
  Caller(PairKeys keys, {this.group = false})
      : _options = keys.all,
        convId = randomBytes(16),
        _kp = kemKeyPair();
  final List<PairKeys> _options;
  final bool group;
  final Uint8List convId;
  final KemKeyPair _kp;
  PairKeys? _used;
  Uint8List? _confirm;

  /// The secret the other phone answered under.
  PairKeys get used => _used!;

  List<MailboxSchedule> get replies => [
        for (final k in _used == null ? _options : [_used!])
          k.replyMailbox(convId, k.role)
      ];
  List<Uint8List> bells(DateTime now) =>
      [for (final k in _options) k.outgoingBell.current(now)];

  /// Re-encrypted on every retry, so repeats do not look alike.
  List<(Uint8List mailbox, Uint8List frame)> rings(DateTime now) => [
        for (final k in _options)
          (
            k.outgoing.current(now),
            sealBox(
                k.ringKey(k.role),
                pad(
                    concat([
                      convId,
                      u64(now.millisecondsSinceEpoch),
                      [group ? 1 : 0],
                      _kp.publicKey
                    ]),
                    _plain),
                emptyBytes)
          )
      ];

  List<(Uint8List mailbox, Uint8List frame)> cancel(DateTime now) => [
        for (final k in _options)
          (_peerReplies(k).current(now), _reply(k, convId, [2]))
      ];

  MailboxSchedule _peerReplies(PairKeys k) =>
      k.replyMailbox(convId, 1 - k.role);

  (PairKeys, Uint8List) _open(Uint8List frame) {
    for (final k in _used == null ? _options : [_used!]) {
      try {
        return (k, _openReply(k, convId, frame));
      } on CryptoException {
        continue;
      }
    }
    throw const ProtocolException('not for us');
  }

  /// Null means declined.
  SessionKeys? onReply(Uint8List frame) {
    final (k, m) = _open(frame);
    if (m.length == 1 && m[0] == 0) return null;
    if (m.length != 1 + kemCiphertextBytes + kemPublicKeyBytes || m[0] != 1) {
      throw const ProtocolException('bad reply');
    }
    final ct1 = Uint8List.sublistView(m, 1, 1 + kemCiphertextBytes);
    final pkR =
        Uint8List.fromList(Uint8List.sublistView(m, 1 + kemCiphertextBytes));
    final ss1 = kemDecapsulate(ct1, _kp.secretKey);
    final e = kemEncapsulate(pkR);
    final root = _root(k, convId, _kp.publicKey, ct1, pkR, e.ciphertext, ss1,
        e.sharedSecret);
    _used = k;
    _confirm = concat([[3], e.ciphertext, kdf(root, 'confirm')]);
    return SessionKeys._(root, true, _kp, pkR);
  }

  bool isDecline(Uint8List frame) {
    final (_, m) = _open(frame);
    return m.length == 1 && m[0] == 0;
  }

  /// Sent after [onReply], and again if the other phone did not hear it.
  (Uint8List mailbox, Uint8List frame) confirm(DateTime now) =>
      (_peerReplies(used).current(now), _reply(used, convId, _confirm!));

  void dispose() => _kp.dispose();
}

/// The phone that was asked.
class Callee {
  Callee(this.keys, this.ring);
  final PairKeys keys;
  final Ring ring;
  KemKeyPair? _kp;
  Uint8List? _ct1, _ss1;

  MailboxSchedule get replies => keys.replyMailbox(ring.convId, keys.role);
  MailboxSchedule get peerReplies =>
      keys.replyMailbox(ring.convId, 1 - keys.role);

  Uint8List decline() => _reply(keys, ring.convId, [0]);

  /// Safe to call again if the caller did not hear the first one.
  Uint8List accept() {
    if (_kp == null) {
      final e = kemEncapsulate(ring.publicKey);
      _ct1 = e.ciphertext;
      _ss1 = e.sharedSecret;
      _kp = kemKeyPair();
    }
    return _reply(
        keys, ring.convId, concat([[1], _ct1!, _kp!.publicKey]));
  }

  /// Null means the caller hung up.
  SessionKeys? onReply(Uint8List frame) {
    final m = _openReply(keys, ring.convId, frame);
    if (m.length == 1 && m[0] == 2) return null;
    final kp = _kp;
    if (kp == null || m.length != 1 + kemCiphertextBytes + 32 || m[0] != 3) {
      throw const ProtocolException('bad confirmation');
    }
    final ct2 = Uint8List.sublistView(m, 1, 1 + kemCiphertextBytes);
    final root = _root(keys, ring.convId, ring.publicKey, _ct1!, kp.publicKey,
        ct2, Uint8List.fromList(_ss1!), kemDecapsulate(ct2, kp.secretKey));
    final tag = Uint8List.sublistView(m, 1 + kemCiphertextBytes);
    if (!constantTimeEquals(kdf(root, 'confirm'), tag)) {
      throw const ProtocolException('confirmation mismatch');
    }
    wipe(_ss1!);
    return SessionKeys._(root, false, kp, ring.publicKey);
  }

  void dispose() {
    _kp?.dispose();
    if (_ss1 != null) wipe(_ss1!);
  }
}

Uint8List _reply(PairKeys k, Uint8List convId, List<int> m) => sealBox(
    k.replyKey(convId, k.role), pad(Uint8List.fromList(m), _plain), emptyBytes);

Uint8List _openReply(PairKeys k, Uint8List convId, Uint8List frame) =>
    unpad(openBox(k.replyKey(convId, 1 - k.role), frame, emptyBytes));
