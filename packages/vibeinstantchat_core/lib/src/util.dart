import 'dart:convert';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

class ProtocolException implements Exception {
  const ProtocolException(this.message);
  final String message;
  @override
  String toString() => 'ProtocolException: $message';
}

final emptyBytes = Uint8List(0);

Uint8List utf8Bytes(String s) => Uint8List.fromList(utf8.encode(s));

Uint8List concat(List<List<int>> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return b.toBytes();
}

Uint8List u64(int v) => Uint8List(8)..buffer.asByteData().setUint64(0, v);

/// Domain-separated KDF: keyed BLAKE2b over len(label) || label || data.
/// Callers only pass fixed-length fields in [data].
Uint8List kdf(Uint8List key, String label, [List<List<int>> data = const []]) =>
    _kdf(key, 'vibeinstantchat/1/$label', data);

/// The same for the connection to a relay. The label is minute's, so that apps
/// made from it can share a relay. Conversations use other labels.
Uint8List relayKdf(Uint8List? key, String label,
        [List<List<int>> data = const []]) =>
    _kdf(key, 'minute/1/$label', data);

Uint8List _kdf(Uint8List? key, String label, List<List<int>> data) {
  final l = utf8Bytes(label);
  return blake2b(concat([[l.length], l, ...data]), key: key);
}

/// Encrypts with a fresh random nonce: nonce || ciphertext || mac.
Uint8List sealBox(Uint8List key, Uint8List plain, Uint8List ad) {
  final nonce = randomBytes(nonceBytes);
  return concat([nonce, aeadSeal(key, nonce, plain, ad)]);
}

Uint8List openBox(Uint8List key, Uint8List box, Uint8List ad) {
  if (box.length < nonceBytes + macBytes) {
    throw const CryptoException('truncated');
  }
  return aeadOpen(key, Uint8List.sublistView(box, 0, nonceBytes),
      Uint8List.sublistView(box, nonceBytes), ad);
}

/// Length-prefixed zero padding to exactly [size] bytes.
Uint8List pad(Uint8List data, int size) {
  if (data.length + 2 > size) throw const ProtocolException('too long');
  final out = Uint8List(size);
  out.buffer.asByteData().setUint16(0, data.length);
  out.setAll(2, data);
  return out;
}

Uint8List unpad(Uint8List padded) {
  if (padded.length < 2) throw const ProtocolException('bad padding');
  final n = ByteData.sublistView(padded).getUint16(0);
  if (n + 2 > padded.length) throw const ProtocolException('bad padding');
  return Uint8List.sublistView(padded, 2, n + 2);
}
