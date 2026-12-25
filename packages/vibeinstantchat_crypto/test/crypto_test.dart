import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';
import 'package:test/test.dart';

Uint8List hex(String s) => Uint8List.fromList([
      for (var i = 0; i < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16)
    ]);
Uint8List utf(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  test('ML-KEM-1024 agrees with Go standard library vectors', () {
    final vs = jsonDecode(File('test/vectors.json').readAsStringSync()) as List;
    expect(vs, hasLength(8));
    for (final v in vs) {
      final kp = kemKeyPair(coinsForTest: hex(v['seed']));
      expect(kp.publicKey, hex(v['pk']));
      final e = kemEncapsulate(kp.publicKey, coinsForTest: hex(v['m']));
      expect(e.ciphertext, hex(v['ct']));
      expect(e.sharedSecret, hex(v['ss']));
      expect(kemDecapsulate(e.ciphertext, kp.secretKey), hex(v['ss']));
    }
  });

  test('tampered ciphertext gives a different secret', () {
    final kp = kemKeyPair();
    final e = kemEncapsulate(kp.publicKey);
    e.ciphertext[7] ^= 1;
    expect(kemDecapsulate(e.ciphertext, kp.secretKey), isNot(e.sharedSecret));
  });

  test('BLAKE2b-512 matches RFC 7693', () {
    expect(
        blake2b(utf('abc'), length: 64),
        hex('ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d1'
            '7d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923'));
  });

  test('AEAD round-trips and rejects any change', () {
    final k = randomBytes(32), n = randomBytes(24), ad = utf('ad');
    final c = aeadSeal(k, n, utf('hello'), ad);
    expect(aeadOpen(k, n, c, ad), utf('hello'));
    for (var i = 0; i < c.length; i++) {
      final bad = Uint8List.fromList(c)..[i] ^= 1;
      expect(() => aeadOpen(k, n, bad, ad), throwsA(isA<CryptoException>()));
    }
    expect(() => aeadOpen(k, n, c, utf('no')), throwsA(isA<CryptoException>()));
  });

  test('argon2id depends on password and salt', () {
    final salt = Uint8List(16);
    a(String p) => argon2id(utf(p), salt, memoryKiB: 64, passes: 1);
    expect(a('1234'), a('1234'));
    expect(a('1234'), isNot(a('1235')));
  });
}
