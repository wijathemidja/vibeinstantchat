import 'dart:convert';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'transport.dart';
import 'util.dart';

/// Encrypts everything between a phone and the relay, so that a front door or
/// a Tor node in between learns no mailboxes. All messages have one size. The
/// relay's side, with the handshake explained, is relay/seal.go.
class Seal {
  Seal._(Uint8List root)
      : _in = relayKdf(root, 'seal-relay'),
        _out = relayKdf(root, 'seal-phone');

  static const _plain = 2 + 1 + 32 + frameBytes;
  static const wireBytes = _plain + macBytes;

  final Uint8List _in, _out;
  int _inCount = 0, _outCount = 0;

  static String fingerprint(Uint8List relayKey) => base64Url
      .encode(relayKdf(null, 'relay-key', [relayKey]))
      .replaceAll('=', '');

  /// Phone's side of the handshake. [expected] is the relay link's fragment.
  static Future<Seal> connect(
      String expected,
      Future<Uint8List> Function() read,
      void Function(Uint8List) write) async {
    final relayKey = await read();
    if (relayKey.length != kemPublicKeyBytes ||
        fingerprint(relayKey) != expected) {
      throw const ProtocolException('wrong relay key');
    }
    final static = kemEncapsulate(relayKey);
    final fresh = kemKeyPair();
    try {
      final hello = concat([static.ciphertext, fresh.publicKey]);
      write(hello);
      final reply = await read();
      if (reply.length != kemCiphertextBytes + 32) {
        throw const ProtocolException('bad relay reply');
      }
      final ct = Uint8List.sublistView(reply, 0, kemCiphertextBytes);
      final shared = kemDecapsulate(ct, fresh.secretKey);
      final root =
          relayKdf(static.sharedSecret, 'seal', [shared, relayKey, hello, ct]);
      final proof = relayKdf(root, 'seal-proof');
      var diff = 0;
      for (var i = 0; i < 32; i++) {
        diff |= proof[i] ^ reply[kemCiphertextBytes + i];
      }
      if (diff != 0) {
        throw const ProtocolException('the relay does not hold its key');
      }
      final seal = Seal._(root);
      wipe(root);
      wipe(shared);
      return seal;
    } finally {
      fresh.dispose();
      wipe(static.sharedSecret);
    }
  }

  static Uint8List _nonce(int n) => concat([Uint8List(nonceBytes - 8), u64(n)]);

  Uint8List seal(Uint8List m) =>
      aeadSeal(_out, _nonce(_outCount++), pad(m, _plain), emptyBytes);

  Uint8List open(Uint8List m) {
    if (m.length != wireBytes) throw const ProtocolException('bad size');
    return unpad(aeadOpen(_in, _nonce(_inCount++), m, emptyBytes));
  }

  void dispose() {
    wipe(_in);
    wipe(_out);
  }
}
