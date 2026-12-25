import 'dart:convert';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'transport.dart';
import 'util.dart';

const _headerPlain = 16 + kemCiphertextBytes + kemPublicKeyBytes;
const _headerSealed = nonceBytes + _headerPlain + macBytes;
const _bodyPlain = frameBytes - _headerSealed - macBytes;

/// Largest payload one frame carries.
const maxPayloadBytes = _bodyPlain - 2;

/// Messages nobody collected in time leave gaps. Only the other phone can make
/// one, and following it takes a moment.
const _maxSkip = 20000;

/// Double ratchet with ML-KEM in place of Diffie-Hellman.
///
/// Each message has its own key. Whoever holds the turn also mixes a fresh
/// KEM secret into the root on their next send, so a stolen key stops working
/// after one round trip. Headers are encrypted, so the relay sees no counters.
///
/// The transport is ordered but may drop frames. Keys for dropped messages
/// are discarded, never stored.
class Ratchet {
  Ratchet({
    required Uint8List root,
    required bool initiator,
    required KemKeyPair mine,
    required Uint8List peerPublicKey,
  })  : _root = kdf(root, 'ratchet-root'),
        _sendChain = kdf(root, initiator ? 'chain-i' : 'chain-r'),
        _recvChain = kdf(root, initiator ? 'chain-r' : 'chain-i'),
        _sendHeader = kdf(root, initiator ? 'header-i' : 'header-r'),
        _recvHeader = kdf(root, initiator ? 'header-r' : 'header-i'),
        _mine = mine,
        _peer = peerPublicKey,
        _turn = initiator;

  /// Starts from a shared secret alone, so that either phone can write first
  /// and neither has to be there. Until each has heard from the other, the
  /// keys are only as secret as [secret]; fresh ones take over from then on.
  factory Ratchet.fromSecret(Uint8List secret, int role) {
    KemKeyPair pair(int role) => kemKeyPair(
        coins: blake2b(utf8Bytes('thread-kem'),
            key: kdf(secret, 'thread-kem', [[role]]), length: 64));
    final theirs = pair(1 - role);
    theirs.dispose();
    return Ratchet(
        root: kdf(secret, 'thread-root'),
        initiator: role == 0,
        mine: pair(role),
        peerPublicKey: theirs.publicKey);
  }

  Ratchet._saved(
      List<Uint8List> k, List<int> n, this._turn)
      : _root = k[0],
        _sendChain = k[1],
        _recvChain = k[2],
        _sendHeader = k[3],
        _recvHeader = k[4],
        _mine = KemKeyPair(k[5], k[6]),
        _peer = k[7],
        _stepCt = k[8],
        _stepPk = k[9],
        _step = n[0],
        _sendStep = n[1],
        _recvStep = n[2],
        _sendN = n[3],
        _recvN = n[4];

  factory Ratchet.fromJson(Map<String, dynamic> j) => Ratchet._saved(
      [for (final k in j['k'] as List) base64.decode(k as String)],
      (j['n'] as List).cast<int>(),
      j['t'] as bool);

  Map<String, Object> toJson() => {
        'k': [
          for (final k in [
            _root, _sendChain, _recvChain, _sendHeader, _recvHeader, //
            _mine.publicKey, _mine.secretKey, _peer, _stepCt, _stepPk
          ])
            base64.encode(k)
        ],
        'n': [_step, _sendStep, _recvStep, _sendN, _recvN],
        't': _turn,
      };

  Uint8List _root, _sendChain, _recvChain;
  final Uint8List _sendHeader, _recvHeader;
  KemKeyPair _mine;
  Uint8List _peer;
  bool _turn;
  int _step = 0, _sendStep = 0, _recvStep = 0, _sendN = 0, _recvN = 0;
  Uint8List _stepCt = Uint8List(kemCiphertextBytes);
  Uint8List _stepPk = Uint8List(kemPublicKeyBytes);
  bool _dead = false;

  /// Number of KEM steps so far.
  int get step => _step;

  static (Uint8List, Uint8List) _advanceRoot(Uint8List root, Uint8List ss) {
    final mixed = kdf(root, 'mix', [ss]);
    final r = (kdf(mixed, 'root'), kdf(mixed, 'chain'));
    wipe(mixed);
    wipe(ss);
    return r;
  }

  Uint8List seal(Uint8List payload) {
    if (_dead) throw const ProtocolException('conversation closed');
    final body = pad(payload, _bodyPlain);
    if (_turn) {
      final e = kemEncapsulate(_peer);
      final (root, chain) = _advanceRoot(_root, e.sharedSecret);
      wipe(_root);
      wipe(_sendChain);
      _mine.dispose();
      _mine = kemKeyPair();
      _root = root;
      _sendChain = chain;
      _sendStep = ++_step;
      _sendN = 0;
      _stepCt = e.ciphertext;
      _stepPk = _mine.publicKey;
      _turn = false;
    }
    final header = sealBox(_sendHeader,
        concat([u64(_sendStep), u64(_sendN), _stepCt, _stepPk]), emptyBytes);
    final mk = kdf(_sendChain, 'message');
    final next = kdf(_sendChain, 'next');
    wipe(_sendChain);
    _sendChain = next;
    _sendN++;
    // Single-use key, so a fixed nonce is safe.
    final sealed = aeadSeal(mk, Uint8List(nonceBytes), body, header);
    wipe(mk);
    wipe(body);
    return concat([header, sealed]);
  }

  /// Throws without changing any state if the frame is not authentic.
  Uint8List open(Uint8List frame) {
    if (_dead) throw const ProtocolException('conversation closed');
    if (frame.length != frameBytes) throw const ProtocolException('bad frame');
    final sealedHeader = Uint8List.sublistView(frame, 0, _headerSealed);
    final h = openBox(_recvHeader, sealedHeader, emptyBytes);
    final v = ByteData.sublistView(h);
    final step = v.getUint64(0), n = v.getUint64(8);

    // Copies, so that a frame that fails leaves the real keys alone.
    var chain = Uint8List.fromList(_recvChain);
    var from = _recvN;
    Uint8List? root;
    void follow(String label) {
      final next = kdf(chain, label);
      wipe(chain);
      chain = next;
    }

    if (step != _recvStep) {
      if (_turn || step != _step + 1) {
        wipe(chain);
        throw const ProtocolException('stale or unexpected key');
      }
      final ct = Uint8List.sublistView(h, 16, 16 + kemCiphertextBytes);
      wipe(chain);
      (root, chain) = _advanceRoot(_root, kemDecapsulate(ct, _mine.secretKey));
      from = 0;
    }
    final Uint8List payload;
    try {
      if (n < from || n - from > _maxSkip) {
        throw const ProtocolException('replayed or too far ahead');
      }
      for (var i = from; i < n; i++) {
        follow('next');
      }
      final mk = kdf(chain, 'message');
      try {
        payload = unpad(aeadOpen(mk, Uint8List(nonceBytes),
            Uint8List.sublistView(frame, _headerSealed), sealedHeader));
      } finally {
        wipe(mk);
      }
    } on Object {
      wipe(chain);
      if (root != null) wipe(root);
      rethrow;
    }

    follow('next');
    wipe(_recvChain);
    _recvChain = chain;
    _recvN = n + 1;
    if (root != null) {
      wipe(_root);
      _root = root;
      _step = _recvStep = step;
      _peer = Uint8List.fromList(
          Uint8List.sublistView(h, 16 + kemCiphertextBytes));
      _mine.dispose();
      _turn = true;
    }
    return payload;
  }

  void dispose() {
    _dead = true;
    for (final k in [_root, _sendChain, _recvChain, _sendHeader, _recvHeader]) {
      wipe(k);
    }
    _mine.dispose();
  }
}
