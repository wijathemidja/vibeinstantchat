import 'dart:async';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'util.dart';

/// What pairing produces. [role] breaks symmetry between the two phones.
class PairResult {
  PairResult(this.secret, this.role, this.code);
  final Uint8List secret;
  final int role;

  /// Six digits both people must compare aloud.
  final String code;
}

/// Reliable, ordered message pipe over a local link (Bluetooth).
abstract interface class PairingLink {
  Future<void> send(Uint8List message);
  Future<Uint8List> receive();
}

/// Commit-then-reveal key agreement. The commitment stops a man in the middle
/// from searching for keys that give matching codes: they get one blind
/// guess in a million, and the people comparing see the mismatch.
abstract final class Pairing {
  /// Replies to give before asking the person to start again.
  static const maxReplies = 5;

  static Future<PairResult> initiate(PairingLink link) async {
    final kp = kemKeyPair();
    try {
      final nonceA = randomBytes(32);
      final commit = _commit(nonceA, kp.publicKey);
      await link.send(concat([kp.publicKey, commit]));
      final reply = await link.receive();
      if (reply.length != kemCiphertextBytes + 32) {
        throw const ProtocolException('bad pairing reply');
      }
      final ct = Uint8List.sublistView(reply, 0, kemCiphertextBytes);
      await link.send(nonceA);
      return _finish(kemDecapsulate(ct, kp.secretKey),
          [kp.publicKey, commit, reply, nonceA], 0);
    } finally {
      kp.dispose();
    }
  }

  /// [beforeReply] runs before each reply. A reply lets the other side work out
  /// the code while it can still back out, so whoever retries must count them.
  static Future<PairResult> respond(PairingLink link,
      {void Function()? beforeReply}) async {
    final first = await link.receive();
    if (first.length != kemPublicKeyBytes + 32) {
      throw const ProtocolException('bad pairing offer');
    }
    final pk = Uint8List.sublistView(first, 0, kemPublicKeyBytes);
    final commit = Uint8List.sublistView(first, kemPublicKeyBytes);
    beforeReply?.call();
    final e = kemEncapsulate(pk);
    final reply = concat([e.ciphertext, randomBytes(32)]);
    await link.send(reply);
    final nonceA = await link.receive();
    if (nonceA.length != 32 ||
        !constantTimeEquals(_commit(nonceA, pk), commit)) {
      throw const ProtocolException('pairing commitment mismatch');
    }
    return _finish(e.sharedSecret, [pk, commit, reply, nonceA], 1);
  }

  static Uint8List _commit(Uint8List nonce, Uint8List pk) =>
      kdf(nonce, 'pair-commit', [pk]);

  static PairResult _finish(
      Uint8List ss, List<Uint8List> transcript, int role) {
    final h = blake2b(concat(transcript));
    final secret = kdf(ss, 'pair-secret', [h]);
    final sas = ByteData.sublistView(kdf(ss, 'pair-code', [h])).getUint64(0);
    wipe(ss);
    // Unsigned remainder; the bias over 2^64 is negligible.
    final n = BigInt.from(sas).toUnsigned(64) % BigInt.from(1000000);
    return PairResult(secret, role, n.toString().padLeft(6, '0'));
  }
}
