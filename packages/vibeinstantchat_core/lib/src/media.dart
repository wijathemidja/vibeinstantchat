import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart' show randomBytes, wipe;

import 'ratchet.dart';

enum MediaKind { photo, video }

/// The longest video.
const maxVideoTime = Duration(seconds: 10);

/// Ten seconds of video should be about 1.6 MB, but some phones ignore the
/// quality they are asked for.
const maxPhotoBytes = 400 * 1024, maxVideoBytes = 4 * 1024 * 1024;

int maxMediaBytes(MediaKind k) =>
    k == MediaKind.photo ? maxPhotoBytes : maxVideoBytes;

enum MediaState {
  /// On its way, in either direction.
  moving,

  /// It arrived, and can be looked at until the conversation ends.
  ready,

  /// Removed early: blocked, or making room for newer ones.
  gone,
  failed,
}

/// A photo or video in a conversation. The bytes exist only in memory: until
/// the conversation ends.
class Media {
  Media(this.kind);
  final MediaKind kind;
  MediaState state = MediaState.moving;

  /// From 0 to 1, while [MediaState.moving].
  double progress = 0;
  Uint8List? bytes;

  /// Whether this phone has looked for nudity in it and found none.
  bool checked = false;

  /// Whether it was opened on this phone.
  bool seen = false;

  void forget() {
    if (bytes != null) wipe(bytes!);
    bytes = null;
  }
}

// Every piece starts with: id (4), kind (1), total size (4), index (2).
const _head = 11;

/// What fits after a frame's own two bytes and the piece's header.
const pieceBytes = maxPayloadBytes - 2 - _head;

int _pieces(int size) => (size + pieceBytes - 1) ~/ pieceBytes;

/// Sends one item over one link. The relay drops frames for slow phones, so
/// only a few pieces travel at once, and lost ones are sent again.
class Upload {
  Upload(this.media, Uint8List bytes, this.seat, {Uint8List? id})
      : id = id ?? randomBytes(4),
        _bytes = Uint8List.fromList(bytes),
        _sentAt = List.filled(_pieces(bytes.length), null),
        _got = List.filled(_pieces(bytes.length), false);

  static const window = 40, retryAfter = Duration(seconds: 4);
  static const giveUpAfter = Duration(seconds: 45);

  /// Null when a group's host is passing on someone else's.
  final Media? media;
  final Uint8List id;
  final int seat;
  final Uint8List _bytes;
  final List<DateTime?> _sentAt;
  final List<bool> _got;
  DateTime? _progressAt;

  bool get done => _got.every((g) => g);
  double get progress => _got.where((g) => g).length / _got.length;

  bool stalled(DateTime now) =>
      now.difference(_progressAt ??= now) > giveUpAfter;

  /// The next piece to send, or null if it is better to wait.
  Uint8List? next(DateTime now) {
    _progressAt ??= now;
    var flying = 0;
    int? fresh, lost;
    for (var i = 0; i < _got.length; i++) {
      final at = _sentAt[i];
      if (_got[i]) continue;
      if (at == null) {
        fresh ??= i;
      } else if (now.difference(at) > retryAfter) {
        lost ??= i;
      } else {
        flying++;
      }
    }
    final i = lost ?? fresh;
    if (i == null || flying >= window) return null;
    _sentAt[i] = now;
    final start = i * pieceBytes, end = start + pieceBytes;
    final data = Uint8List.sublistView(
        _bytes, start, end < _bytes.length ? end : _bytes.length);
    final out = Uint8List(_head + data.length)..setAll(0, id);
    out.buffer.asByteData()
      ..setUint8(4, (media?.kind ?? MediaKind.photo).index)
      ..setUint32(5, _bytes.length)
      ..setUint16(9, i);
    return out..setAll(_head, data);
  }

  /// Handles the list of pieces the other phone has.
  void onHave(Uint8List bitmap, DateTime now) {
    for (var i = 0; i < _got.length && i ~/ 8 < bitmap.length; i++) {
      if (!_got[i] && bitmap[i ~/ 8] & (1 << (i % 8)) != 0) {
        _got[i] = true;
        _progressAt = now;
      }
    }
  }

  void dispose() => wipe(_bytes);
}

/// Collects one item from one link.
class Download {
  Download._(this.id, this.media, this.seat, int size, this.started)
      : _bytes = Uint8List(size),
        _got = List.filled(_pieces(size), false);

  static const giveUpAfter = Duration(seconds: 45);

  /// Null if the piece is malformed or the item is too large.
  static Download? begin(Uint8List piece, int seat, DateTime now) {
    if (piece.length <= _head || piece[4] >= MediaKind.values.length) {
      return null;
    }
    final kind = MediaKind.values[piece[4]];
    final size = ByteData.sublistView(piece).getUint32(5);
    if (size == 0 || size > maxMediaBytes(kind)) return null;
    return Download._(idOf(piece), Media(kind), seat, size, now);
  }

  static Uint8List idOf(Uint8List m) => Uint8List.fromList(m.sublist(0, 4));

  final Uint8List id;
  final Media media;
  final int seat;
  final Uint8List _bytes;
  final List<bool> _got;
  DateTime started;
  int _sinceReport = 0;

  bool get done => _got.every((g) => g);
  bool stalled(DateTime now) => now.difference(started) > giveUpAfter;

  /// Returns true when it is time to tell the sender what has arrived.
  bool add(Uint8List piece, DateTime now) {
    final v = ByteData.sublistView(piece);
    final i = v.getUint16(9), start = i * pieceBytes;
    if (v.getUint32(5) != _bytes.length || i >= _got.length) return false;
    final want = i == _got.length - 1 ? _bytes.length - start : pieceBytes;
    if (piece.length - _head != want) return false;
    if (_got[i]) return true;
    _bytes.setRange(start, start + want, piece, _head);
    _got[i] = true;
    started = now;
    media.progress = _got.where((g) => g).length / _got.length;
    if (!done && ++_sinceReport < 10) return false;
    _sinceReport = 0;
    return true;
  }

  Uint8List report() {
    final bitmap = Uint8List((_got.length + 7) ~/ 8);
    for (var i = 0; i < _got.length; i++) {
      if (_got[i]) bitmap[i ~/ 8] |= 1 << (i % 8);
    }
    return Uint8List.fromList([...id, ...bitmap]);
  }

  /// Hands the finished bytes to [media].
  void finish() {
    media
      ..bytes = _bytes
      ..progress = 1
      ..state = MediaState.ready;
  }

  void dispose() => wipe(_bytes);
}
