import 'dart:async';
import 'dart:typed_data';

import 'pairing.dart';
import 'util.dart';

const pairingServiceUuid = '696e7374-616e-4d00-8a01-000000000001';
const pairingCharacteristicUuid = '696e7374-616e-4d00-8a01-000000000002';

/// Splits messages into packets: a 2-byte length, then the bytes.
class PacketLink implements PairingLink {
  PacketLink(this._write, this.packetSize);
  final Future<void> Function(Uint8List packet) _write;
  final int packetSize;
  static const maxMessage = 4096;

  /// Pairing takes turns, so more than this is someone filling up memory.
  static const maxWaiting = 4;

  final _ready = <Uint8List>[];
  final _buffer = BytesBuilder();
  Completer<Uint8List>? _waiting;
  Object? _error;

  void onPacket(Uint8List p) {
    _buffer.add(p);
    while (_buffer.length >= 2) {
      final b = _buffer.toBytes();
      final n = b[0] << 8 | b[1];
      if (n > maxMessage) return fail(const ProtocolException('too long'));
      if (b.length < 2 + n) return;
      _buffer
        ..clear()
        ..add(b.sublist(2 + n));
      final m = b.sublist(2, 2 + n);
      final w = _waiting;
      _waiting = null;
      if (w != null) {
        w.complete(m);
      } else if (_ready.length < maxWaiting) {
        _ready.add(m);
      } else {
        return fail(const ProtocolException('too many'));
      }
    }
  }

  void fail(Object error) {
    _error ??= error;
    _waiting?.completeError(error);
    _waiting = null;
  }

  @override
  Future<Uint8List> receive() {
    if (_ready.isNotEmpty) return Future.value(_ready.removeAt(0));
    if (_error != null) return Future.error(_error!);
    return (_waiting = Completer<Uint8List>())
        .future
        .timeout(const Duration(seconds: 20));
  }

  @override
  Future<void> send(Uint8List m) async {
    final all = Uint8List(m.length + 2)
      ..[0] = m.length >> 8
      ..[1] = m.length & 255
      ..setAll(2, m);
    for (var i = 0; i < all.length; i += packetSize) {
      final end = i + packetSize < all.length ? i + packetSize : all.length;
      await _write(Uint8List.sublistView(all, i, end));
    }
  }
}
