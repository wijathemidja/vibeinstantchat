import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'mailbox.dart';
import 'media.dart';
import 'ratchet.dart';
import 'thread.dart';
import 'thread_store.dart';
import 'transport.dart';
import 'util.dart';

/// How much may wait for people who are away. The paid upgrade raises it.
class WaitLimits {
  const WaitLimits(this.time, this.messages, this.bytes);
  final Duration time;
  final int messages, bytes;

  static const free = WaitLimits(Duration(days: 1), 50, 20 * 1024 * 1024);
  static const plus = WaitLimits(longestWait, 500, 100 * 1024 * 1024);
}

enum SendResult { ok, tooLong, queueFull, nobody }

// What a message is. New ones go at the end; phones ignore those they do not
// know. Each starts with: kind (1), id (8), time (8), timer in seconds (4).
const _opText = 0,
    _opReceipt = 1,
    _opMedia = 2,
    _opScreenshot = 3,
    _opTimer = 4,
    _opInvite = 5,
    _opLeft = 6;
const _head = 21;

/// The longest text, in bytes.
const maxTextBytes = maxPayloadBytes - _head;

/// What one frame of a photo or video holds.
const _pieceBytes = frameBytes - nonceBytes - macBytes - 4;

int _pieces(int size) => (size + _pieceBytes - 1) ~/ _pieceBytes;

class _Upload {
  _Upload(this.frames, this.total);
  final Uint8List frames;
  final int total;
  final Set<int> flying = {}, stored = {};
  int? next() {
    if (flying.length >= 40) return null;
    for (var i = 0; i < total; i++) {
      if (!stored.contains(i) && !flying.contains(i)) return i;
    }
    return null;
  }
}

class _Flight {
  _Flight(this.at, this.done);
  final DateTime at;
  final void Function(bool ok) done;
}

/// All chats. Messages go to the relay, which holds them until the other phone
/// has saved them, so nobody has to be there at the same time.
class Threads {
  Threads(this._relay, this._store, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final RelayTransport _relay;
  final ThreadStore _store;
  final DateTime Function() _now;
  WaitLimits limits = WaitLimits.free;

  final _threads = <String, Thread>{};
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  final _subs = <StreamSubscription<Object?>>[];
  Timer? _tick, _flushTimer, _retry;
  bool _closed = false;

  /// The relay has no room. Messages stay on this phone until it does.
  bool relayFull = false;
  String? _run;

  final _boxes = <String, void Function(Delivery d)>{};
  int _day = 0;
  final _flights = <String, _Flight>{};
  final _uploads = <Way, _Upload>{};
  final _downloads = <ChatMessage, Set<int>>{};
  final _arrived = <ChatMessage, Map<int, Uint8List>>{};
  final _dirty = <Thread>{};
  final _confirm = <Uint8List>[];

  /// The relay allows 40 messages a second. This leaves room for the rest.
  static const frameEvery = Duration(milliseconds: 36);
  static const _answerWithin = Duration(seconds: 20);
  static const _maxMessages = 5000, _maxSeen = 2000;
  static const _maxKeptBytes = 1024 * 1024 * 1024;

  /// Newest activity first.
  List<Thread> get list => _threads.values.where((t) => !t.leaving).toList()
    ..sort((a, b) => b.active.compareTo(a.active));
  Thread? operator [](String id) => _threads[id];
  int get unread => list.fold(0, (n, t) => n + t.unread);

  Future<void> open() async {
    for (final raw in await _store.load()) {
      final t = Thread.fromJson(
          jsonDecode(utf8.decode(raw)) as Map<String, dynamic>);
      _threads[t.id] = t;
      wipe(raw);
    }
    if (_closed) return;
    final kept = <String>{};
    for (final t in _threads.values) {
      for (final m in t.all.where((m) => m.isMedia && m.mediaKey != null)) {
        kept.add(_file(m));
        if (!m.complete) await _resume(m);
      }
    }
    for (final name in await _store.listMedia()) {
      if (!kept.contains(name)) await _store.deleteMedia(name);
    }
    if (_closed) return;
    _subs
      ..add(_relay.deliveries.listen(_onDelivery))
      ..add(_relay.replies.listen(_onReply))
      ..add(_relay.online.listen(_onOnline));
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
    _expire();
    _listen();
    if (_relay.isOnline) _onOnline(true);
    _notify();
  }

  void _notify() {
    if (!_closed) _changes.add(null);
  }

  // Chats -------------------------------------------------------------------

  /// Starts a chat with someone met in person. Wipes [secret].
  Future<Thread> add(String contact, Uint8List secret, int role) async {
    final t = Thread(contact, [Peer.begin(secret, role, contact: contact)],
        contact: contact, made: _now());
    wipe(secret);
    _threads[t.id] = t;
    await _save(t);
    _listen();
    if (_run == null) _hello();
    _notify();
    return t;
  }

  /// Starts a group. Every two members get a secret of their own, sent through
  /// the chats this phone already has with them, so they need not have met.
  Future<Thread?> group(List<String> contacts) async {
    final chats = [for (final c in contacts) ?_threads[c]];
    if (chats.length < 2 || chats.length > maxGuests || chats.any((t) => t.isGroup)) {
      return null;
    }
    final gid = randomBytes(16), n = chats.length + 1;
    final secrets = [for (var i = 0; i < n * n; i++) randomBytes(32)];
    Uint8List between(int a, int b) => secrets[min(a, b) * n + max(a, b)];
    final t = Thread(hex(gid), [
      for (var i = 1; i < n; i++)
        Peer.begin(between(0, i), 0, seat: i, contact: chats[i - 1].contact)
    ], made: _now());
    _threads[t.id] = t;
    await _save(t);
    for (var i = 1; i < n; i++) {
      final body = concat([
        gid,
        [i, n],
        for (var k = 0; k < n; k++) k == i ? Uint8List(32) : between(i, k)
      ]);
      await _hidden(chats[i - 1], _opInvite, body);
    }
    secrets.forEach(wipe);
    _listen();
    _notify();
    return t;
  }

  void _join(Thread from, Uint8List body) {
    if (from.isGroup || body.length < 18) return;
    final id = hex(body.sublist(0, 16)), me = body[16], n = body[17];
    if (_threads.containsKey(id) ||
        n < 3 ||
        n > maxGuests + 1 ||
        me == 0 ||
        me >= n ||
        body.length != 18 + 32 * n) {
      return;
    }
    final t = Thread(id, [
      for (var k = 0; k < n; k++)
        if (k != me)
          Peer.begin(
              Uint8List.fromList(body.sublist(18 + 32 * k, 50 + 32 * k)),
              me < k ? 0 : 1,
              seat: k,
              contact: k == 0 ? from.contact : null)
    ], made: _now());
    _notice(t, 0, 'added you to a group');
    _threads[id] = t;
    _dirty.add(t);
    _listen();
  }

  /// Deletes what was said, but keeps the person.
  Future<void> clear(Thread t) async {
    for (final m in t.messages.toList()) {
      _drop(t, m);
    }
    await _save(t);
    _notify();
  }

  /// Deletes a chat. A group is told first.
  Future<void> remove(Thread t) async {
    if (t.isGroup && !t.leaving && t.here.isNotEmpty) {
      t.leaving = true;
      for (final m in t.all.toList()) {
        _drop(t, m);
      }
      await _hidden(t, _opLeft, Uint8List(0));
      _notify();
      return;
    }
    await _erase(t);
  }

  Future<void> _erase(Thread t) async {
    for (final m in t.all.toList()) {
      _drop(t, m);
    }
    _threads.remove(t.id);
    _dirty.remove(t);
    t.forget();
    await _store.delete(t.id);
    _listen();
    _notify();
  }

  Future<void> setTimer(Thread t, Duration timer) async {
    if (t.timer == timer) return;
    t.timer = timer;
    _notice(t, null, timerText(timer));
    await _hidden(t, _opTimer, Uint8List(0));
    _notify();
  }

  static String timerText(Duration d) => d == Duration.zero
      ? 'turned off disappearing messages'
      : 'set messages to disappear ${spell(d)} after they are read';

  static String spell(Duration d) {
    final (n, unit) = d.inDays >= 7 && d.inDays % 7 == 0
        ? (d.inDays ~/ 7, 'week')
        : d.inDays > 0
            ? (d.inDays, 'day')
            : d.inHours > 0
                ? (d.inHours, 'hour')
                : d.inMinutes > 0
                    ? (d.inMinutes, 'minute')
                    : (d.inSeconds, 'second');
    return '$n $unit${n == 1 ? '' : 's'}';
  }

  // Sending -----------------------------------------------------------------

  Iterable<ChatMessage> get _outgoing => _threads.values
      .expand((t) => t.all)
      .where((m) => m.mine && m.ways.values.any((w) => !w.done));

  /// Messages that have not arrived everywhere yet.
  int get waiting {
    final now = _now();
    return _outgoing
        .where((m) =>
            m.kind != ChatKind.hidden && m.state(now) != ChatState.failed)
        .length;
  }

  bool _roomFor(int bytes) {
    final now = _now();
    final moving = _outgoing.where((m) => m.state(now) != ChatState.failed);
    final held = moving.fold(0,
        (n, m) => n + m.size * m.ways.values.where((w) => !w.done).length);
    return waiting < limits.messages && held + bytes <= limits.bytes;
  }

  Future<SendResult> sendText(Thread t, String text) async {
    if (utf8.encode(text).length > maxTextBytes) return SendResult.tooLong;
    if (t.here.isEmpty) return SendResult.nobody;
    if (!_roomFor(0)) return SendResult.queueFull;
    await _add(t, ChatKind.text, text: text);
    return SendResult.ok;
  }

  /// Groups can share photos only: a video for seven people would hold up
  /// everything else for minutes.
  bool canSend(Thread t, MediaKind kind) =>
      !t.isGroup || kind == MediaKind.photo;

  /// The caller keeps [bytes] and should wipe them.
  Future<SendResult> sendMedia(Thread t, MediaKind kind, Uint8List bytes) async {
    if (bytes.isEmpty || bytes.length > maxMediaBytes(kind) || !canSend(t, kind)) {
      return SendResult.tooLong;
    }
    if (t.here.isEmpty) return SendResult.nobody;
    if (!_roomFor(bytes.length * t.here.length)) return SendResult.queueFull;
    final key = randomBytes(32), size = bytes.length;
    final frames = {
      for (var i = 0; i < _pieces(size); i++) i: _sealPiece(key, i, bytes)
    };
    await _store.writeFrames(_fileOf(key), frames);
    await _add(t, kind == MediaKind.photo ? ChatKind.photo : ChatKind.video,
        mediaKey: key, size: size, checked: true);
    return SendResult.ok;
  }

  Future<void> reportScreenshot(Thread t) async {
    _notice(t, null, 'took a screenshot');
    await _hidden(t, _opScreenshot, Uint8List(0));
    _notify();
  }

  Future<void> _hidden(Thread t, int op, Uint8List body) =>
      _add(t, ChatKind.hidden, op: op, body: body);

  Future<void> _add(Thread t, ChatKind kind,
      {String text = '',
      int op = 0,
      Uint8List? body,
      Uint8List? mediaKey,
      int size = 0,
      bool checked = false}) async {
    t.all.add(ChatMessage(
        id: hex(randomBytes(8)),
        kind: kind,
        at: _now(),
        text: text,
        op: op,
        body: body,
        mediaKey: mediaKey,
        size: size,
        checked: checked,
        read: true,
        timer: t.timer,
        ways: {for (final p in t.here) p.seat: Way()}));
    _makeRoom(t);
    await _save(t);
    _notify();
    _wake();
  }

  /// Tries again after nobody collected it in time.
  Future<void> resend(Thread t, ChatMessage m) async {
    for (final w in m.ways.values.where((w) => !w.done)) {
      w
        ..run = null
        ..until = null;
    }
    await _save(t);
    _notify();
    _wake();
  }

  Uint8List _payload(ChatMessage m, int seat) {
    final op = switch (m.kind) {
      ChatKind.hidden => m.op,
      ChatKind.photo || ChatKind.video => _opMedia,
      _ => _opText,
    };
    final head = Uint8List(_head)..setAll(1, unhex(m.id));
    head.buffer.asByteData()
      ..setUint8(0, op)
      ..setUint64(9, m.at.millisecondsSinceEpoch)
      ..setUint32(17, m.timer.inSeconds);
    return concat([
      head,
      if (m.kind == ChatKind.hidden)
        m.body!
      else if (m.isMedia) ...[
        [m.mediaKind.index],
        m.mediaKey!,
        u64(m.size),
        [seat],
      ] else
        utf8.encode(m.text)
    ]);
  }

  bool _pumping = false, _again = false;

  void _wake() {
    _again = true;
    if (_pumping || _closed) return;
    _pumping = true;
    unawaited(_pump().whenComplete(() => _pumping = false));
  }

  Future<void> _pump() async {
    while (!_closed && _run != null && _relay.isOnline && !relayFull) {
      _again = false;
      final bool sent;
      try {
        sent = await _sendOne();
      } on Exception {
        // The phone could not save. Sending without that could reuse a key.
        _retryLater();
        return;
      }
      if (sent) {
        await Future<void>.delayed(frameEvery);
      } else if (!_again) {
        return;
      }
    }
  }

  void _retryLater() {
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 30), () {
      relayFull = false;
      _notify();
      _wake();
    });
  }

  bool _hand(Uint8List box, Uint8List frame, bool week,
      void Function(bool ok) done) {
    if (!_relay.store(box, frame, week: week)) return false;
    _flights[mailboxKey(frameKey(box, frame))] = _Flight(_now(), done);
    return true;
  }

  /// Hands one frame to the relay. False if there is nothing to send now.
  Future<bool> _sendOne() async {
    final run = _run;
    // Receipts first: they let the other phone forget what it is waiting for.
    for (final t in _threads.values) {
      // Also those who left, who wait to hear that everyone knows.
      for (final p in t.peers) {
        if (p.owed.isEmpty || p.telling) continue;
        final ids = p.owed.take(500).toList();
        final head = Uint8List(_head)..[0] = _opReceipt;
        if (!await _sendSealed(t, p, concat([head, ...ids.map(unhex)]), true,
            (ok) {
          p.telling = false;
          if (!ok) return;
          p.owed.removeWhere(ids.contains);
          _touch(t);
        })) {
          return false;
        }
        p.telling = true;
        return true;
      }
    }
    (Thread, ChatMessage, int, Way)? photo;
    for (final t in _threads.values) {
      for (final m in t.all) {
        if (!m.mine) continue;
        for (final MapEntry(key: seat, value: w) in m.ways.entries) {
          if (w.done || w.run != null || w.flying) continue;
          if (m.isMedia) {
            if (m.mediaKey == null) continue;
            final u = _uploads[w];
            if (u == null || u.stored.length < u.total) {
              if (u == null || u.next() != null) photo ??= (t, m, seat, w);
              continue;
            }
          }
          final p = t.peer(seat)!;
          final keep = m.kind == ChatKind.hidden ? longestWait : limits.time;
          final sent = await _sendSealed(
              t, p, _payload(m, seat), keep > WaitLimits.free.time, (ok) {
            w.flying = false;
            if (!ok) return;
            _uploads.remove(w);
            w
              ..run = run
              ..until = _now().add(keep);
            _relay.bell(p.theirBell(_now()));
            _touch(t);
          });
          if (sent) w.flying = true;
          return sent;
        }
      }
    }
    if (photo == null) return false;
    // Pieces of photos and videos go last, so that text overtakes them.
    final (t, m, seat, w) = photo;
    var u = _uploads[w];
    if (u == null) {
      final frames = await _store.readFrames(_file(m));
      if (frames == null || frames.length < _pieces(m.size) * frameBytes) {
        m.gone = true; // Lost from this phone.
        t.all.remove(m);
        _touch(t);
        return true;
      }
      u = _uploads[w] = _Upload(frames, _pieces(m.size));
    }
    final i = u.next();
    if (i == null) return false;
    final up = u;
    final sent = _hand(
        _pieceBox(m.mediaKey!, seat),
        Uint8List.sublistView(
            up.frames, i * frameBytes, (i + 1) * frameBytes),
        limits.time > WaitLimits.free.time, (ok) {
      up.flying.remove(i);
      if (ok) up.stored.add(i);
      m.progress = up.stored.length / up.total;
      _notify();
    });
    if (sent) up.flying.add(i);
    return sent;
  }

  Future<bool> _sendSealed(Thread t, Peer p, Uint8List payload, bool week,
      void Function(bool ok) done) async {
    final frame = p.ratchet.seal(payload);
    // Saved before it leaves, so that no key is ever used twice.
    await _save(t);
    if (_closed) return false;
    return _hand(p.outbox(_now()), frame, week, done);
  }

  void _onReply(RelayReply r) {
    switch (r.kind) {
      case ReplyKind.hello:
        _onRun(mailboxKey(r.id));
      case ReplyKind.stored || ReplyKind.refused:
        final f = _flights.remove(mailboxKey(r.id));
        if (f == null) return;
        final ok = r.kind == ReplyKind.stored;
        if (!ok) {
          relayFull = true;
          _retryLater();
        }
        f.done(ok);
        _notify();
        _wake();
    }
  }

  /// Whether this relay does not know how to hold messages, such as minute's
  /// own. It then hangs up when asked, which must not go on forever.
  bool relayTooOld = false;
  int _unanswered = 0;

  void _hello() {
    // Nothing to ask for without anyone to write to.
    if (!_relay.isOnline || _threads.isEmpty || relayTooOld) return;
    _unanswered++;
    _relay.hello();
  }

  void _onOnline(bool on) {
    if (!on && _unanswered >= 3) relayTooOld = true;
    _run = null;
    final lost = _flights.values.toList();
    _flights.clear();
    for (final f in lost) {
      f.done(false);
    }
    _uploads.clear();
    if (on) _hello();
    _notify();
  }

  void _onRun(String run) {
    _run = run;
    _unanswered = 0;
    relayFull = false;
    final now = _now();
    for (final t in _threads.values) {
      for (final w in t.all.expand((m) => m.ways.values)) {
        // The relay started afresh and lost what it held: send it again.
        if (!w.done && w.run != null && w.run != run && w.until!.isAfter(now)) {
          w
            ..run = null
            ..until = null;
        }
      }
    }
    _wake();
  }

  // Receiving ---------------------------------------------------------------

  void _listen() {
    final now = _now(), ids = <Uint8List>[];
    _day = now.millisecondsSinceEpoch ~/ dayPeriod.inMilliseconds;
    _boxes.clear();
    void add(Uint8List id, void Function(Delivery d) f) {
      ids.add(id);
      _boxes[mailboxKey(id)] = f;
    }

    for (final t in _threads.values) {
      for (final p in t.peers) {
        for (final id in p.inboxes(now)) {
          add(id, (d) => _onFrame(t, p, d));
        }
      }
      for (final m in t.all) {
        if (!m.mine && m.isMedia && !m.complete && m.mediaKey != null) {
          add(_pieceBox(m.mediaKey!, m.slot), (d) => _onPiece(t, m, d));
        }
      }
    }
    _relay.listen(ids);
  }

  /// What the relay should notify this phone about while the app is closed.
  List<Uint8List> bells() {
    final now = _now();
    return [
      for (final t in _threads.values)
        if (!t.leaving)
          for (final p in t.here) ...p.bells(now)
    ];
  }

  void _onDelivery(Delivery d) {
    if (d.key == null || _closed) return;
    _boxes[d.mailbox]?.call(d);
  }

  void _onFrame(Thread t, Peer p, Delivery d) {
    // Confirmed even if it cannot be read, or it would come back for ever.
    _confirm.add(d.key!);
    try {
      final payload = p.ratchet.open(d.frame);
      _dirty.add(t);
      if (payload.length >= _head) _apply(t, p, payload);
    } on Exception {
      // A repeat, or not from them.
    }
    _flushSoon();
  }

  void _apply(Thread t, Peer p, Uint8List payload) {
    final v = ByteData.sublistView(payload);
    final op = payload[0], id = hex(payload.sublist(1, 9)), now = _now();
    final body = Uint8List.fromList(payload.sublist(_head));
    if (op == _opReceipt) {
      _onReceipt(t, p, body);
      return;
    }
    if (t.seen.contains(id)) {
      final had = t.all.where((m) => m.id == id).firstOrNull;
      if (had?.complete ?? true) p.owed.add(id);
      return;
    }
    t.seen.add(id);
    if (t.seen.length > _maxSeen) t.seen.removeAt(0);
    final sent = v.getUint64(9), ms = now.millisecondsSinceEpoch;
    // Nobody can make a message look newer than it is.
    final at = DateTime.fromMillisecondsSinceEpoch(
        sent > ms || sent < 0 ? ms : sent);
    final timer = Duration(seconds: v.getUint32(17));
    var whole = true;
    if (t.leaving) {
      if (op == _opLeft) p.left = true;
    } else {
      switch (op) {
        case _opText:
          t.all.add(ChatMessage(
              id: id,
              kind: ChatKind.text,
              at: at,
              seat: p.seat,
              text: utf8.decode(body, allowMalformed: true),
              timer: timer));
        case _opMedia when body.length == 42 && body[0] < MediaKind.values.length:
          final kind = MediaKind.values[body[0]];
          final size = ByteData.sublistView(body).getUint64(33);
          if (size <= 0 || size > maxMediaBytes(kind)) break;
          final m = ChatMessage(
              id: id,
              kind: kind == MediaKind.photo ? ChatKind.photo : ChatKind.video,
              at: at,
              seat: p.seat,
              mediaKey: Uint8List.fromList(body.sublist(1, 33)),
              size: size,
              slot: body[41],
              complete: false,
              timer: timer);
          t.all.add(m);
          _downloads[m] = {};
          whole = false; // They hear about it once all of it is here.
          _listen();
        case _opScreenshot:
          _notice(t, p.seat, 'took a screenshot');
        case _opTimer:
          t.timer = timer;
          _notice(t, p.seat, timerText(timer));
        case _opInvite:
          _join(t, body);
        case _opLeft when t.isGroup:
          p.left = true;
          for (final m in t.all) {
            m.ways.remove(p.seat);
          }
          _notice(t, p.seat, 'left');
      }
    }
    if (whole) p.owed.add(id);
    _makeRoom(t);
  }

  void _notice(Thread t, int? seat, String text) => t.all.add(ChatMessage(
      id: hex(randomBytes(8)),
      kind: ChatKind.notice,
      at: _now(),
      seat: seat,
      text: text,
      read: seat == null,
      timer: t.timer,
      expires: seat == null && t.timer > Duration.zero
          ? _now().add(t.timer)
          : null));

  void _onReceipt(Thread t, Peer p, Uint8List ids) {
    final got = {
      for (var i = 0; i + 8 <= ids.length; i += 8) hex(ids.sublist(i, i + 8))
    };
    for (final m in t.all.where((m) => m.mine && got.contains(m.id)).toList()) {
      final w = m.ways[p.seat];
      if (w == null || w.done) continue;
      w.done = true;
      _uploads.remove(w);
      if (m.ways.values.any((w) => !w.done)) continue;
      if (m.kind == ChatKind.hidden) {
        _drop(t, m);
      } else if (m.timer > Duration.zero) {
        // For the sender, time starts when everyone has it.
        m.expires = _now().add(m.timer);
      }
    }
  }

  void _onPiece(Thread t, ChatMessage m, Delivery d) {
    _confirm.add(d.key!);
    final got = _downloads[m];
    if (got != null && !m.complete) {
      final i = _pieceIndex(m.mediaKey!, d.frame);
      if (i != null && i < _pieces(m.size) && got.add(i)) {
        (_arrived[m] ??= {})[i] = d.frame;
        m.progress = got.length / _pieces(m.size);
        if (got.length == _pieces(m.size)) {
          _dirty.add(t);
        }
      }
    }
    _flushSoon();
  }

  Future<void> _resume(ChatMessage m) async {
    final got = _downloads[m] = {};
    final frames = await _store.readFrames(_file(m));
    if (frames == null) return;
    for (var i = 0; (i + 1) * frameBytes <= frames.length; i++) {
      final f = Uint8List.sublistView(
          frames, i * frameBytes, (i + 1) * frameBytes);
      if (_pieceIndex(m.mediaKey!, f) == i) got.add(i);
    }
    m.progress = got.length / _pieces(m.size);
  }

  void _flushSoon() =>
      _flushTimer ??= Timer(const Duration(milliseconds: 50), () {
        _flushTimer = null;
        unawaited(_flush());
      });

  /// Saves what arrived, and only then lets the relay forget it.
  Future<void> _flush() async {
    final keys = _confirm.toList(), pieces = Map.of(_arrived);
    _confirm.clear();
    _arrived.clear();
    var listen = false;
    try {
      for (final MapEntry(key: m, value: frames) in pieces.entries) {
        if (m.mediaKey != null) await _store.writeFrames(_file(m), frames);
      }
      for (final t in _threads.values) {
        for (final m in t.all.where((m) => pieces.containsKey(m))) {
          if (_downloads[m]?.length != _pieces(m.size) || m.complete) continue;
          m.complete = true;
          _downloads.remove(m);
          t.peer(m.seat!)?.owed.add(m.id);
          _dirty.add(t);
          listen = true;
        }
      }
      final changed = _dirty.toList();
      _dirty.clear();
      for (final t in changed) {
        if (_threads.containsKey(t.id)) await _save(t);
      }
    } on Exception {
      // The phone may be full. The relay keeps it all until this works.
      _confirm.insertAll(0, keys);
      for (final MapEntry(key: m, value: frames) in pieces.entries) {
        _arrived[m] = {...frames, ...?_arrived[m]};
      }
      _dirty.addAll(_threads.values);
      if (!_closed) {
        _flushTimer ??= Timer(const Duration(seconds: 5), () {
          _flushTimer = null;
          unawaited(_flush());
        });
      }
      return;
    }
    if (_closed) return;
    if (listen) _listen();
    _relay.confirm(keys);
    _notify();
    _wake();
  }

  // Looking after what is kept ----------------------------------------------

  /// Everything shown so far has been seen: disappearing ones start to count.
  void markRead(Thread t) {
    final now = _now();
    var changed = false;
    for (final m in t.all) {
      if (m.mine || m.read || !m.complete) continue;
      m.read = changed = true;
      if (m.timer > Duration.zero) m.expires = now.add(m.timer);
    }
    if (!changed) return;
    _touch(t);
    _notify();
  }

  /// A photo or video, or null if it is not here. The caller should wipe it.
  Future<Uint8List?> openMedia(ChatMessage m) async {
    final key = m.mediaKey;
    if (key == null || m.gone || !m.complete) return null;
    final frames = await _store.readFrames(_file(m));
    if (frames == null || m.mediaKey == null) return null;
    final n = _pieces(m.size);
    if (frames.length < n * frameBytes) return null;
    final out = Uint8List(m.size);
    try {
      for (var i = 0; i < n; i++) {
        final p = _openPiece(key,
            Uint8List.sublistView(frames, i * frameBytes, (i + 1) * frameBytes));
        final start = i * _pieceBytes;
        out.setRange(start, min(start + _pieceBytes, m.size), p, 4);
        wipe(p);
      }
    } on CryptoException {
      return null;
    }
    return out;
  }

  Future<void> setChecked(Thread t, ChatMessage m) async {
    m.checked = true;
    await _save(t);
  }

  /// Deletes a photo or video that must not be shown again.
  Future<void> refuse(Thread t, ChatMessage m) async {
    m.gone = true;
    _dropMedia(m);
    await _save(t);
    _notify();
  }

  Future<void> delete(Thread t, ChatMessage m) async {
    _drop(t, m);
    await _save(t);
    _notify();
  }

  void _drop(Thread t, ChatMessage m) {
    t.all.remove(m);
    m.ways.values.forEach(_uploads.remove);
    if (m.isMedia) _dropMedia(m);
    m.forget();
  }

  void _dropMedia(ChatMessage m) {
    _downloads.remove(m);
    _arrived.remove(m);
    if (m.mediaKey == null) return;
    unawaited(_store.deleteMedia(_file(m)).catchError((_) {}));
    wipe(m.mediaKey!);
    m.mediaKey = null;
  }

  void _makeRoom(Thread t) {
    while (t.all.length > _maxMessages) {
      _drop(t, t.all.first);
    }
    var kept = 0;
    final media = [
      for (final t in _threads.values)
        for (final m in t.all)
          if (m.isMedia && m.mediaKey != null) m
    ]..sort((a, b) => b.at.compareTo(a.at));
    for (final m in media) {
      kept += m.size;
      if (kept > _maxKeptBytes) {
        m.gone = true;
        _dropMedia(m);
      }
    }
  }

  void _onTick() {
    final now = _now();
    if (now.millisecondsSinceEpoch ~/ dayPeriod.inMilliseconds != _day) {
      _listen();
    }
    _expire();
    var late = false;
    for (final e in _flights.entries.toList()) {
      if (now.difference(e.value.at) < _answerWithin) continue;
      _flights.remove(e.key);
      e.value.done(false);
      late = true;
    }
    if (late) _wake();
  }

  void _expire() {
    final now = _now();
    for (final t in _threads.values.toList()) {
      final old = t.all
          .where((m) =>
              !(m.expires?.isAfter(now) ?? true) ||
              // Nothing for the app is worth keeping after it failed.
              m.kind == ChatKind.hidden && m.state(now) == ChatState.failed ||
              !m.complete && now.difference(m.at) > longestWait * 2)
          .toList();
      for (final m in old) {
        _drop(t, m);
      }
      if (t.leaving && t.all.isEmpty) {
        unawaited(_erase(t));
      } else if (old.isNotEmpty) {
        _touch(t);
        _notify();
      }
    }
  }

  void _touch(Thread t) {
    _dirty.add(t);
    _flushSoon();
  }

  Future<void> _save(Thread t) async {
    // Once closed, the keys in memory are wiped and must not reach the file.
    if (_closed || !identical(_threads[t.id], t)) return;
    final raw = utf8Bytes(jsonEncode(t.toJson()));
    return _store.save(t.id, raw);
  }

  // Pieces ------------------------------------------------------------------

  static String _fileOf(Uint8List key) => hex(kdf(key, 'media-file'));
  static String _file(ChatMessage m) => _fileOf(m.mediaKey!);

  /// Every recipient has their own, so nobody can empty another's.
  static Uint8List _pieceBox(Uint8List key, int seat) =>
      kdf(key, 'media-box', [[seat]]);

  static Uint8List _index(int i) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, i);

  /// The nonce follows from the place, so sending again gives the same frame,
  /// which the relay then recognises. Every photo has a key of its own.
  static Uint8List _sealPiece(Uint8List key, int i, Uint8List bytes) {
    final nonce = Uint8List.sublistView(
        kdf(key, 'media-nonce', [_index(i)]), 0, nonceBytes);
    final start = i * _pieceBytes;
    final plain = Uint8List(4 + _pieceBytes)..setAll(0, _index(i));
    plain.setAll(
        4,
        Uint8List.sublistView(
            bytes, start, min(start + _pieceBytes, bytes.length)));
    final out = concat([nonce, aeadSeal(key, nonce, plain, emptyBytes)]);
    wipe(plain);
    return out;
  }

  static Uint8List _openPiece(Uint8List key, Uint8List frame) => aeadOpen(
      key,
      Uint8List.sublistView(frame, 0, nonceBytes),
      Uint8List.sublistView(frame, nonceBytes),
      emptyBytes);

  static int? _pieceIndex(Uint8List key, Uint8List frame) {
    try {
      final p = _openPiece(key, frame);
      final i = ByteData.sublistView(p).getUint32(0);
      wipe(p);
      return i;
    } on CryptoException {
      return null;
    }
  }

  /// Forgets everything in memory. What was saved stays. Done once the last
  /// writing is.
  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    _tick?.cancel();
    _flushTimer?.cancel();
    _retry?.cancel();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    for (final t in _threads.values) {
      t.forget();
    }
    _threads.clear();
    unawaited(_changes.close());
    await _store.close();
  }
}
