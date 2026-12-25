import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'handshake.dart';
import 'mailbox.dart';
import 'media.dart';
import 'transport.dart';

/// The most that is kept at once. The oldest go first, so that neither a long
/// chat nor someone flooding it can use up the phone's memory.
const maxMessages = 2000, maxKeptBytes = 64 * 1024 * 1024;

/// Other people in a group, not counting the host.
const maxGuests = 7;

class Message {
  Message(this.id, this.text, this.seat, this.mine,
      {this.notice = false, this.media});
  final int id;
  final String text;

  /// Who wrote it. The host is always seat 0.
  final int seat;
  final bool mine;

  /// A system notice, such as a screenshot warning.
  final bool notice;

  final Media? media;
}

/// New kinds go at the end. Phones ignore the ones they do not know.
enum _Kind { beat, text, end, screenshot, roster, piece, have }

/// One encrypted connection to one phone.
class Link {
  Link(this._keys, this._relay, this._now) {
    _lastHeard = _now();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
    _send(_Kind.beat, 0);
  }

  static const beatEvery = 15, silenceLimit = Duration(seconds: 60);

  final SessionKeys _keys;
  final RelayTransport _relay;
  final DateTime Function() _now;
  late final Timer _tick;
  late DateTime _lastHeard;
  void Function(_Kind kind, int seat, Uint8List data)? _onData;
  void Function(List<Media> cut)? _onClosed;
  void Function()? _onHeard;
  final _uploads = <Upload>[];
  final _downloads = <String, Download>{};

  /// Finished ones, so that late repeats are answered but not collected again.
  final _finished = <String, Uint8List>{};
  int _seconds = 0;
  bool _closed = false;

  int get accent => _keys.accent;
  List<Uint8List> get mailboxes =>
      _closed ? const [] : _keys.incoming.listening(_now());

  bool _send(_Kind kind, int seat, [List<int> data = const []]) {
    if (_closed || !_relay.isOnline) return false;
    try {
      return _relay.publish(_keys.outgoing.current(_now()),
          _keys.ratchet.seal(Uint8List.fromList([kind.index, seat, ...data])));
    } on Exception {
      return false;
    }
  }

  bool _handle(Delivery d) {
    if (_closed || !mailboxes.any((m) => mailboxKey(m) == d.mailbox)) {
      return false;
    }
    final Uint8List m;
    try {
      m = _keys.ratchet.open(d.frame);
    } on Exception {
      return true; // Forged, replayed or damaged: drop it silently.
    }
    _lastHeard = _now();
    // Now they are certainly listening.
    _onHeard?.call();
    _onHeard = null;
    if (m.length < 2 || m[0] >= _Kind.values.length) return true;
    final kind = _Kind.values[m[0]];
    if (kind == _Kind.end) {
      _close();
    } else if (kind != _Kind.beat) {
      _onData?.call(kind, m[1], Uint8List.sublistView(m, 2));
    }
    return true;
  }

  void _onTick() {
    if (_now().difference(_lastHeard) > silenceLimit) return _close();
    // Heartbeats look like messages and keep the KEM ratchet turning.
    if (++_seconds % beatEvery == 0) _send(_Kind.beat, 0);
  }

  void end() {
    _send(_Kind.end, 0);
    _close();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _tick.cancel();
    final cut = [
      for (final u in _uploads) ?u.media,
      for (final d in _downloads.values) d.media,
    ];
    for (final u in _uploads) {
      u.dispose();
    }
    for (final d in _downloads.values) {
      d.dispose();
    }
    _uploads.clear();
    _downloads.clear();
    _keys.ratchet.dispose();
    _onClosed?.call(cut);
  }
}

/// A live conversation between two or more phones. Messages exist only in
/// this object, until it ends.
///
/// A group is a star: every guest has their own encrypted link to the host,
/// whose phone passes messages on. Guests need not have met each other.
class Conversation {
  Conversation.host(this._now, {this.group = false, bool Function()? waiting})
      : isHost = true,
        _waiting = waiting ?? (() => false) {
    _start();
  }

  Conversation.guest(this._now, Link link, String contact,
      {this.group = false})
      : isHost = false,
        _waiting = (() => false) {
    _start();
    _mySeat = 1;
    _accent = link.accent;
    _attach(0, link, contact);
  }

  final DateTime Function() _now;
  final bool group, isHost;

  /// True while more people may still join, which keeps an empty group open.
  final bool Function() _waiting;

  final _links = <int, Link>{};
  final _contacts = <int, String>{};
  Set<int> _seats = {};
  final _messages = <Message>[];
  final _changes = StreamController<void>.broadcast();
  late final Timer _tick;
  int _seconds = 0, _nextId = 0, _nextSeat = 1, _mySeat = 0, _accent = 0;
  bool _ended = false;
  Timer? _pump;
  int _turn = 0;

  List<Message> get messages => List.unmodifiable(_messages);
  Stream<void> get changes => _changes.stream;
  bool get ended => _ended;
  int get mySeat => _mySeat;

  /// Same on every phone here; restyles avatars for each conversation.
  int get accent => _accent;

  /// Everyone else present.
  List<int> get others =>
      (isHost ? _links.keys : {0, ..._seats}.where((s) => s != _mySeat))
          .toList()
        ..sort();

  /// The contact in [seat], if this phone has met them directly.
  String? contactAt(int seat) => _contacts[seat];

  int get keyRotations =>
      _links.values.fold(0, (n, l) => n + l._keys.ratchet.step);
  List<Uint8List> get mailboxes =>
      [for (final l in _links.values) ...l.mailboxes];

  void _start() {
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  /// Host only: someone accepted.
  void join(Link link, String contact) {
    if (_ended) return link.end();
    if (_nextSeat == 1) _accent = link.accent;
    link._onHeard = _sendRoster;
    _attach(_nextSeat++, link, contact);
    _changes.add(null);
  }

  void _attach(int seat, Link link, String contact) {
    _links[seat] = link;
    _contacts[seat] = contact;
    link._onData = (kind, from, data) => _onData(seat, kind, from, data);
    link._onClosed = (cut) => _onClosed(seat, cut);
  }

  void _onData(int seat, _Kind kind, int from, Uint8List data) {
    if (isHost) {
      // Guests cannot speak as someone else: their link decides the seat.
      from = seat;
      if (kind == _Kind.roster) return;
      if (group && (kind == _Kind.text || kind == _Kind.screenshot)) {
        for (final e in _links.entries.toList()) {
          if (e.key != seat) e.value._send(kind, seat, data);
        }
      }
    } else if (kind == _Kind.roster) {
      if (!group || data.isEmpty) return;
      _mySeat = from;
      _accent = data.length < 4 ? _accent : ByteData.sublistView(data).getUint32(0);
      _seats = data.skip(4).toSet();
      _changes.add(null);
      return;
    } else if (!group) {
      from = 0;
    }
    if (kind == _Kind.text) {
      _show(utf8.decode(data, allowMalformed: true), from, false);
    } else if (kind == _Kind.screenshot) {
      _show('took a screenshot', from, false, notice: true);
    } else if (kind == _Kind.piece) {
      _onPiece(seat, from, data);
    } else if (kind == _Kind.have && data.length > 4) {
      _onHave(seat, data);
    }
  }

  // Photos and videos -------------------------------------------------------

  /// The relay allows 40 frames a second per phone. This leaves room for
  /// everything else, and applies to all uploads together.
  static const pumpEvery = Duration(milliseconds: 36);
  static const _maxDownloads = 3;

  /// Groups can share photos only: a video for seven people would hold up
  /// everything else for minutes.
  bool canSend(MediaKind kind) => !group || kind == MediaKind.photo;

  /// False if offline, too large, or something is still being sent. The caller
  /// keeps ownership of [bytes] and should wipe them.
  bool sendMedia(MediaKind kind, Uint8List bytes) {
    final links = [
      for (final l in _links.values)
        if (l._relay.isOnline) l
    ];
    if (_ended ||
        links.isEmpty ||
        !canSend(kind) ||
        bytes.isEmpty ||
        bytes.length > maxMediaBytes(kind) ||
        _links.values.any((l) => l._uploads.any((u) => u.media != null))) {
      return false;
    }
    final media = Media(kind)
      ..bytes = Uint8List.fromList(bytes)
      ..checked = true;
    final first = Upload(media, bytes, _mySeat);
    for (final (i, l) in links.indexed) {
      l._uploads.add(
          i == 0 ? first : Upload(media, bytes, _mySeat, id: first.id));
    }
    _show('', _mySeat, true, media: media);
    _startPump();
    return true;
  }

  /// The bytes of a photo or video, or null if they are not here. They still
  /// belong to this conversation, which wipes them when it ends.
  Uint8List? openMedia(Message m) {
    final media = m.media;
    if (_ended || media?.state != MediaState.ready) return null;
    if (!media!.seen) {
      media.seen = true;
      _changes.add(null);
    }
    return media.bytes;
  }

  /// Wipes one that must not be shown again.
  void remove(Media media) {
    if (media.state != MediaState.ready) return;
    media
      ..state = MediaState.gone
      ..forget();
    if (!_ended) _changes.add(null);
  }

  void _startPump() =>
      _pump ??= Timer.periodic(pumpEvery, (_) => _sendPiece());

  void _sendPiece() {
    final all = [
      for (final l in _links.values)
        for (final u in l._uploads) (l, u)
    ];
    if (all.isEmpty) {
      _pump?.cancel();
      _pump = null;
      return;
    }
    // Take turns, so one slow phone does not hold up the others.
    final now = _now();
    for (var i = 0; i < all.length; i++) {
      final (link, upload) = all[(_turn + i) % all.length];
      if (!link._relay.isOnline) continue;
      final piece = upload.next(now);
      if (piece == null) continue;
      _turn = (_turn + i + 1) % all.length;
      link._send(_Kind.piece, upload.seat, piece);
      return;
    }
  }

  void _onHave(int seat, Uint8List data) {
    final link = _links[seat], key = mailboxKey(Uint8List.sublistView(data, 0, 4));
    final u = link?._uploads.where((u) => mailboxKey(u.id) == key).firstOrNull;
    if (u == null) return;
    u.onHave(Uint8List.sublistView(data, 4), _now());
    if (u.done) {
      link!._uploads.remove(u);
      u.dispose();
    }
    _progress(u.media);
  }

  /// Updates what the sender sees, once per item however many phones it is
  /// going to.
  void _progress(Media? media) {
    if (media == null || media.state != MediaState.moving) return;
    final left = [
      for (final l in _links.values)
        for (final u in l._uploads)
          if (identical(u.media, media)) u.progress
    ];
    if (left.isEmpty) {
      media.state = MediaState.ready;
    } else {
      media.progress = left.reduce((a, b) => a < b ? a : b);
    }
    _changes.add(null);
  }

  void _onPiece(int seat, int from, Uint8List piece) {
    final link = _links[seat];
    if (link == null || piece.length < 5) return;
    final now = _now(), id = Download.idOf(piece), key = mailboxKey(id);
    final finished = link._finished[key];
    if (finished != null) {
      link._send(_Kind.have, _mySeat, finished);
      return;
    }
    var d = link._downloads[key];
    if (d == null) {
      if (link._downloads.length >= _maxDownloads) return;
      d = Download.begin(piece, from, now);
      if (d == null || !canSend(d.media.kind)) return;
      link._downloads[key] = d;
      _show('', from, false, media: d.media);
    }
    if (d.add(piece, now)) link._send(_Kind.have, _mySeat, d.report());
    if (d.done) {
      link._downloads.remove(key);
      link._finished[key] = d.report();
      if (link._finished.length > 64) {
        link._finished.remove(link._finished.keys.first);
      }
      d.finish();
      _makeRoom();
      if (isHost && group) _passOn(seat, d);
    }
    _changes.add(null);
  }

  /// The host's phone sends a guest's photo on to the others.
  void _passOn(int seat, Download d) {
    for (final e in _links.entries) {
      // Too many waiting means someone is flooding the group.
      if (e.key == seat || e.value._uploads.length >= 8) continue;
      e.value._uploads.add(Upload(null, d.media.bytes!, seat));
    }
    _startPump();
  }

  void _checkTransfers(DateTime now) {
    for (final l in _links.values) {
      for (final u in l._uploads.where((u) => u.stalled(now)).toList()) {
        l._uploads.remove(u);
        u.dispose();
        _fail(u.media);
      }
      l._downloads.removeWhere((_, d) {
        if (!d.stalled(now)) return false;
        d.dispose();
        _fail(d.media);
        return true;
      });
    }
  }

  void _fail(Media? media) {
    if (media == null || media.state != MediaState.moving) return;
    media
      ..state = MediaState.failed
      ..forget();
    _changes.add(null);
  }

  // -------------------------------------------------------------------------

  void _onClosed(int seat, List<Media> cut) {
    _links.remove(seat);
    if (_ended) return;
    // Still going to others, or cut off.
    for (final m in cut) {
      m.state == MediaState.moving && _uploading(m) ? _progress(m) : _fail(m);
    }
    if (!isHost || (_links.isEmpty && !_waiting())) return _close();
    _show('left', seat, false, notice: true);
    _sendRoster();
  }

  bool _uploading(Media media) => _links.values
      .any((l) => l._uploads.any((u) => identical(u.media, media)));

  void _sendRoster() {
    if (!group) return;
    final seats = [0, ..._links.keys];
    final accent = Uint8List(4)..buffer.asByteData().setUint32(0, _accent);
    for (final e in _links.entries) {
      e.value._send(_Kind.roster, e.key, [...accent, ...seats]);
    }
  }

  bool _broadcast(_Kind kind, [List<int> data = const []]) {
    var sent = false;
    for (final l in _links.values.toList()) {
      sent = l._send(kind, _mySeat, data) || sent;
    }
    return sent;
  }

  /// False if offline, alone, ended, empty or too long. Nothing is queued.
  bool sendText(String text) {
    if (_ended || text.trim().isEmpty) return false;
    if (!_broadcast(_Kind.text, utf8.encode(text))) return false;
    _show(text, _mySeat, true);
    return true;
  }

  /// Tells the others this phone's screen was captured.
  void reportScreenshot() {
    if (!_ended && _broadcast(_Kind.screenshot)) {
      _show('took a screenshot', _mySeat, true, notice: true);
    }
  }

  void _show(String text, int seat, bool mine,
      {bool notice = false, Media? media}) {
    _messages.add(Message(
        _nextId++, text, seat, mine,
        notice: notice, media: media));
    if (_messages.length > maxMessages) {
      final i = _messages.indexWhere((m) => m.media?.state != MediaState.moving);
      _messages.removeAt(i).media?.forget();
    }
    if (media != null) _makeRoom();
    _changes.add(null);
  }

  /// Lets go of the oldest photos and videos when there are too many.
  void _makeRoom() {
    var kept = 0;
    for (final m in _messages.reversed) {
      final media = m.media, size = media?.bytes?.length ?? 0;
      kept += size;
      if (size > 0 && kept > maxKeptBytes && media!.state == MediaState.ready) {
        remove(media);
      }
    }
  }

  /// Returns true if the frame belonged to this conversation.
  bool handle(Delivery d) => _links.values.toList().any((l) => l._handle(d));

  void _onTick() {
    _checkTransfers(_now());
    // Frames can get lost, so repeat who is here now and then.
    if (isHost && ++_seconds % 20 == 0) _sendRoster();
  }

  /// Closes an empty group once nobody else can join.
  void checkEmpty() {
    if (isHost && _links.isEmpty && !_waiting()) _close();
  }

  void end() => _close();

  void _close() {
    if (_ended) return;
    _ended = true;
    _tick.cancel();
    _pump?.cancel();
    for (final l in _links.values.toList()) {
      l.end();
    }
    _links.clear();
    for (final m in _messages) {
      m.media?.forget();
    }
    _messages.clear();
    _changes.add(null);
    unawaited(_changes.close());
  }
}
