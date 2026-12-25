/// Synchronous primitives for instantchat. All randomness is the OS CSPRNG.
@DefaultAsset('package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _P = Pointer<Uint8>;

@Native<Int Function(_P, _P, _P)>()
external int mc_kem_keypair(_P pk, _P sk, _P coins);
@Native<Int Function(_P, _P, _P, _P)>()
external int mc_kem_encaps(_P ct, _P ss, _P pk, _P coins);
@Native<Int Function(_P, _P, _P)>()
external int mc_kem_decaps(_P ss, _P ct, _P sk);
@Native<Void Function(_P, Size, _P, Size, _P, Size)>()
external void mc_blake2b(_P out, int outLen, _P key, int keyLen, _P m, int mLen);
@Native<Void Function(_P, _P, _P, _P, _P, Size, _P, Size)>()
external void mc_aead_lock(
    _P ct, _P mac, _P key, _P nonce, _P ad, int adLen, _P pt, int len);
@Native<Int Function(_P, _P, _P, _P, _P, Size, _P, Size)>()
external int mc_aead_unlock(
    _P pt, _P mac, _P key, _P nonce, _P ad, int adLen, _P ct, int len);
@Native<Int Function(_P, _P, Uint32, _P, Uint32, Uint32, Uint32)>()
external int mc_argon2id(
    _P out, _P pass, int passLen, _P salt, int saltLen, int blocks, int passes);
@Native<Int64 Function()>()
external int mc_uptime_ms();
@Native<Int Function(_P, _P, Size)>()
external int mc_equal(_P a, _P b, int len);
@Native<Int Function(_P, Size)>()
external int mc_look_load(_P weights, int len);
@Native<Float Function(_P)>()
external double mc_look(_P rgba);
@Native<Void Function(_P, Size)>()
external void mc_wipe(_P p, int len);

const kemPublicKeyBytes = 1568;
const kemSecretKeyBytes = 3168;
const kemCiphertextBytes = 1568;
const keyBytes = 32;
const nonceBytes = 24;
const macBytes = 16;

class CryptoException implements Exception {
  const CryptoException(this.message);
  final String message;
  @override
  String toString() => 'CryptoException: $message';
}

/// Native scratch memory, wiped before it is freed.
class _Scratch {
  final _blocks = <(_P, int)>[];

  _P alloc(int n) {
    final p = calloc<Uint8>(n == 0 ? 1 : n);
    _blocks.add((p, n));
    return p;
  }

  _P put(Uint8List b) => alloc(b.length)..asTypedList(b.length).setAll(0, b);

  Uint8List take(_P p, int n) => Uint8List.fromList(p.asTypedList(n));

  void close() {
    for (final (p, n) in _blocks) {
      mc_wipe(p, n);
      calloc.free(p);
    }
  }
}

T _scoped<T>(T Function(_Scratch s) f) {
  final s = _Scratch();
  try {
    return f(s);
  } finally {
    s.close();
  }
}

void _len(Uint8List b, int n, String what) {
  if (b.length != n) throw CryptoException('bad $what length ${b.length}');
}

final _rng = Random.secure();

Uint8List randomBytes(int n) {
  final out = Uint8List(n);
  for (var i = 0; i < n; i++) {
    out[i] = _rng.nextInt(256);
  }
  return out;
}

/// The size of the pictures [look] takes, in both directions.
const lookSide = 384;

/// Prepares [look], once for the whole app. False if [weights] are wrong.
bool loadLook(Uint8List weights) =>
    _scoped((s) => mc_look_load(s.put(weights), weights.length) == 0);

/// How likely an RGBA picture is to show nudity or sexual content, from 0 to
/// 1, or -1 if it could not be checked. Slow, so call it from an isolate.
double look(Uint8List rgba) => _scoped((s) {
      _len(rgba, lookSide * lookSide * 4, 'picture');
      return mc_look(s.put(rgba));
    });

/// Best effort: Dart's GC may already have copied the buffer.
void wipe(Uint8List b) => b.fillRange(0, b.length, 0);

class KemKeyPair {
  KemKeyPair(this.publicKey, this.secretKey);
  final Uint8List publicKey;
  final Uint8List secretKey;
  void dispose() => wipe(secretKey);
}

/// A new pair, or the one that always follows from 64 secret [coins].
KemKeyPair kemKeyPair({Uint8List? coins}) => _scoped((s) {
      final given = coins;
      coins ??= randomBytes(64);
      _len(coins!, 64, 'coins');
      final pk = s.alloc(kemPublicKeyBytes), sk = s.alloc(kemSecretKeyBytes);
      final r = mc_kem_keypair(pk, sk, s.put(coins!));
      if (given == null) wipe(coins!);
      if (r != 0) throw CryptoException('keypair failed ($r)');
      return KemKeyPair(
          s.take(pk, kemPublicKeyBytes), s.take(sk, kemSecretKeyBytes));
    });

({Uint8List ciphertext, Uint8List sharedSecret}) kemEncapsulate(
  Uint8List publicKey, {
  Uint8List? coinsForTest,
}) =>
    _scoped((s) {
      _len(publicKey, kemPublicKeyBytes, 'public key');
      final coins = coinsForTest ?? randomBytes(32);
      _len(coins, 32, 'coins');
      final ct = s.alloc(kemCiphertextBytes), ss = s.alloc(32);
      final r = mc_kem_encaps(ct, ss, s.put(publicKey), s.put(coins));
      if (coinsForTest == null) wipe(coins);
      if (r != 0) throw CryptoException('encapsulation failed ($r)');
      return (
        ciphertext: s.take(ct, kemCiphertextBytes),
        sharedSecret: s.take(ss, 32),
      );
    });

/// ML-KEM rejects implicitly: a bad ciphertext gives an unrelated secret, so
/// tampering shows up as an AEAD failure later.
Uint8List kemDecapsulate(Uint8List ciphertext, Uint8List secretKey) =>
    _scoped((s) {
      _len(ciphertext, kemCiphertextBytes, 'ciphertext');
      _len(secretKey, kemSecretKeyBytes, 'secret key');
      final ss = s.alloc(32);
      final r = mc_kem_decaps(ss, s.put(ciphertext), s.put(secretKey));
      if (r != 0) throw CryptoException('decapsulation failed ($r)');
      return s.take(ss, 32);
    });

Uint8List blake2b(Uint8List message, {Uint8List? key, int length = 32}) =>
    _scoped((s) {
      final k = key ?? Uint8List(0);
      if (k.length > 64 || length < 1 || length > 64) {
        throw const CryptoException('bad blake2b parameters');
      }
      final out = s.alloc(length);
      mc_blake2b(
          out, length, s.put(k), k.length, s.put(message), message.length);
      return s.take(out, length);
    });

/// XChaCha20-Poly1305. Returns ciphertext || mac.
Uint8List aeadSeal(
        Uint8List key, Uint8List nonce, Uint8List plaintext, Uint8List ad) =>
    _scoped((s) {
      _len(key, keyBytes, 'key');
      _len(nonce, nonceBytes, 'nonce');
      final n = plaintext.length, out = s.alloc(n + macBytes);
      mc_aead_lock(out, out + n, s.put(key), s.put(nonce), s.put(ad), ad.length,
          s.put(plaintext), n);
      return s.take(out, n + macBytes);
    });

/// Throws [CryptoException] if authentication fails.
Uint8List aeadOpen(
        Uint8List key, Uint8List nonce, Uint8List sealed, Uint8List ad) =>
    _scoped((s) {
      _len(key, keyBytes, 'key');
      _len(nonce, nonceBytes, 'nonce');
      final n = sealed.length - macBytes;
      if (n < 0) throw const CryptoException('truncated');
      final c = s.put(sealed), pt = s.alloc(n);
      final r = mc_aead_unlock(pt, c + n, s.put(key), s.put(nonce), s.put(ad),
          ad.length, c, n);
      if (r != 0) throw const CryptoException('authentication failed');
      return s.take(pt, n);
    });

Uint8List argon2id(
  Uint8List password,
  Uint8List salt, {
  int memoryKiB = 65536,
  int passes = 3,
}) =>
    _scoped((s) {
      if (salt.length < 16) throw const CryptoException('salt too short');
      final out = s.alloc(32);
      final r = mc_argon2id(out, s.put(password), password.length, s.put(salt),
          salt.length, memoryKiB, passes);
      if (r != 0) throw const CryptoException('out of memory');
      return s.take(out, 32);
    });

/// Milliseconds since the phone started. Changing the date does not affect it.
int uptimeMs() => mc_uptime_ms();

bool constantTimeEquals(Uint8List a, Uint8List b) =>
    a.length == b.length &&
    _scoped((s) => mc_equal(s.put(a), s.put(b), a.length) == 1);
