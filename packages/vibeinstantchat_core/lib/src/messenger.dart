import 'dart:async';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'conversation.dart';
import 'handshake.dart';
import 'mailbox.dart';
import 'transport.dart';

enum CallState { idle, calling, incoming, connecting, live }

class _Call {
  _Call(this.contact, PairKeys keys, this.since, this.group)
      : caller = Caller(keys, group: group);
  final String contact;
  final Caller caller;
  final DateTime since;
  final bool group;
  bool joined = false;
}

/// Drives ringing and at most one live conversation at a time.
class Messenger {
  Messenger(this._relay, {DateTime Function()? now, this.onNewSecret})
      : _now = now ?? DateTime.now {
    _sub = _relay.deliveries.listen(_onFrame);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  /// Long enough to notice a notification and enter a PIN.
  static const ringTimeout = Duration(seconds: 120);
  static const _connectTimeout = Duration(seconds: 30);
  static const _maxSkew = Duration(minutes: 2);

  /// A conversation has started: from now on use [next] with this contact, and
  /// keep [used] as the previous secret. Without a listener nothing changes.
  final void Function(String contact, PairKeys used, Uint8List next)?
      onNewSecret;

  final RelayTransport _relay;
  final DateTime Function() _now;
  late final StreamSubscription<Delivery> _sub;
  late final Timer _timer;
  // Not sync: listeners may call straight back in, for example to accept.
  final _changes = StreamController<void>.broadcast();
  final _contacts = <String, PairKeys>{};
  final _seen = <String, DateTime>{};

  CallState _state = CallState.idle;
  final _calls = <_Call>[];
  Callee? _callee;
  String? _calleeContact;
  DateTime? _since;
  Conversation? _live;

  Stream<void> get changes => _changes.stream;
  CallState get state => _state;
  Conversation? get conversation => _live;
  bool get online => _relay.isOnline;

  /// Contacts being called, or whoever is calling.
  List<String> get peers => _calleeContact != null
      ? [_calleeContact!]
      : [for (final c in _calls) c.contact];
  String? get peer => peers.firstOrNull;

  /// Contacts who have not answered yet.
  List<String> get ringing =>
      [for (final c in _calls) if (!c.joined) c.contact];

  bool get isGroup =>
      _live?.group ?? _callee?.ring.group ?? _calls.any((c) => c.group);

  void setContacts(Map<String, PairKeys> contacts) {
    _contacts
      ..clear()
      ..addAll(contacts);
    if (peers.any((p) => !contacts.containsKey(p))) hangUp();
    _listen();
  }

  void _listen() {
    final t = _now();
    _relay.listen([
      for (final c in _contacts.values)
        for (final k in c.all) ...k.incoming.listening(t),
      for (final c in _calls)
        for (final s in c.caller.replies) ...s.listening(t),
      ...?_callee?.replies.listening(t),
      ...?_live?.mailboxes,
    ]);
  }

  void _set(CallState s) {
    _state = s;
    _listen();
    _changes.add(null);
  }

  bool call(String contact) => _start([contact], false);

  /// Starts a group with this phone as host.
  bool callGroup(List<String> contacts) => _start(contacts, true);

  bool _start(List<String> contacts, bool group) {
    if (_state != CallState.idle ||
        contacts.isEmpty ||
        contacts.length > maxGuests ||
        contacts.toSet().length != contacts.length ||
        contacts.any((c) => !_contacts.containsKey(c))) {
      return false;
    }
    final now = _now();
    for (final c in contacts) {
      _calls.add(_Call(c, _contacts[c]!, now, group));
    }
    _set(CallState.calling);
    for (final c in _calls) {
      _ring(c);
      c.caller.bells(now).forEach(_relay.bell);
    }
    return true;
  }

  void _send((Uint8List, Uint8List) m) => _relay.publish(m.$1, m.$2);

  void _ring(_Call c) => c.caller.rings(_now()).forEach(_send);

  void accept() {
    if (_state != CallState.incoming) return;
    _since = _now();
    _set(CallState.connecting);
    _sendAccept();
  }

  void _sendAccept() {
    final callee = _callee!;
    try {
      _relay.publish(callee.peerReplies.current(_now()), callee.accept());
    } on CryptoException {
      // Their app sent a key that is not one.
      callee.dispose();
      _reset();
    }
  }

  void _cancel(_Call c) {
    c.caller.cancel(_now()).forEach(_send);
    c.caller.dispose();
    _calls.remove(c);
  }

  /// Declines, cancels or ends, depending on the state.
  void hangUp() {
    for (final c in _calls.where((c) => !c.joined).toList()) {
      _cancel(c);
    }
    final callee = _callee;
    if (_live != null) {
      _live!.end();
    } else if (callee != null) {
      _relay.publish(callee.peerReplies.current(_now()), callee.decline());
      callee.dispose();
    }
    _reset();
  }

  void _reset() {
    _calls.clear();
    _callee = null;
    _calleeContact = null;
    _live = null;
    _since = null;
    _set(CallState.idle);
  }

  void _goLive(Conversation c) {
    _live = c;
    c.changes.listen(null, onDone: () {
      if (!identical(_live, c)) return;
      _live = null;
      hangUp();
    });
    _set(CallState.live);
  }

  bool _isFor(MailboxSchedule? s, Delivery d) =>
      s != null && s.listening(_now()).any((m) => mailboxKey(m) == d.mailbox);

  void _onFrame(Delivery d) {
    if (_live?.handle(d) ?? false) return;
    for (final c in _calls.toList()) {
      if (c.caller.replies.any((s) => _isFor(s, d))) {
        return _onCallerReply(c, d.frame);
      }
    }
    if (_isFor(_callee?.replies, d)) return _onCalleeReply(d.frame);
    for (final e in _contacts.entries) {
      for (final k in e.value.all) {
        if (_isFor(k.incoming, d)) return _onRing(e.key, k, d.frame);
      }
    }
  }

  void _onCallerReply(_Call c, Uint8List frame) {
    try {
      if (c.joined) {
        // They gave up before hearing our confirmation, or did not hear it.
        // A link that really is dead ends by itself after a minute.
        if (c.caller.isDecline(frame)) return;
        return _send(c.caller.confirm(_now()));
      }
      final r = c.caller.onReply(frame);
      if (r == null) {
        c.caller.dispose();
        _calls.remove(c);
        return _afterCallGone();
      }
      _send(c.caller.confirm(_now()));
      c.joined = true;
      final room = _live ??
          Conversation.host(_now,
              group: c.group, waiting: () => ringing.isNotEmpty);
      if (_live == null) _goLive(room);
      room.join(Link(r, _relay, _now), c.contact);
      _set(CallState.live);
      onNewSecret?.call(c.contact, c.caller.used, r.nextSecret);
    } on Exception {
      return;
    }
  }

  void _afterCallGone() {
    if (_live != null) {
      _live!.checkEmpty();
      _set(_state);
    } else if (_calls.isEmpty) {
      _reset();
    } else {
      _set(_state);
    }
  }

  void _onCalleeReply(Uint8List frame) {
    if (_live != null) return;
    try {
      final callee = _callee!;
      final s = callee.onReply(frame);
      if (s == null) {
        callee.dispose();
        return _reset();
      }
      final contact = _calleeContact!;
      _goLive(Conversation.guest(_now, Link(s, _relay, _now), contact,
          group: callee.ring.group));
      onNewSecret?.call(contact, callee.keys, s.nextSecret);
    } on Exception {
      return;
    }
  }

  void _onRing(String contact, PairKeys keys, Uint8List frame) {
    final ring = Ring.tryOpen(keys, frame);
    if (ring == null) return;
    final now = _now();
    final sent = DateTime.fromMillisecondsSinceEpoch(ring.time);
    if (now.difference(sent).abs() > _maxSkew) return;
    final id = mailboxKey(ring.convId);
    if (_seen.containsKey(id)) return;

    var autoAccept = false;
    if (_state == CallState.calling &&
        _calls.length == 1 &&
        !_calls.single.group &&
        _calls.single.contact == contact) {
      // Both rang at once: role 0's request wins. A group always wins, but
      // has to be accepted because it includes other people.
      if (keys.role == 0 && !ring.group) return;
      _calls.single.caller.dispose();
      _calls.clear();
      autoAccept = !ring.group;
    } else if (_state != CallState.idle) {
      return; // Busy. Not marked as seen, so a retry can still get through.
    }
    _seen[id] = now;
    _calleeContact = contact;
    _since = now;
    _callee = Callee(keys, ring);
    _set(CallState.incoming);
    if (autoAccept) accept();
  }

  void _onTick() {
    final now = _now();
    _seen.removeWhere((_, t) => now.difference(t) > _maxSkew * 3);
    for (final c in _calls.where((c) => !c.joined).toList()) {
      final elapsed = now.difference(c.since);
      if (elapsed > ringTimeout) {
        _cancel(c);
        _afterCallGone();
      } else if (elapsed.inSeconds > 0 && elapsed.inSeconds % 4 == 0) {
        _ring(c);
      }
    }
    final since = _since;
    if (since != null && _live == null) {
      final elapsed = now.difference(since);
      final connecting = _state == CallState.connecting;
      if (elapsed > (connecting ? _connectTimeout : ringTimeout)) {
        return hangUp();
      }
      if (connecting && elapsed.inSeconds > 0 && elapsed.inSeconds % 4 == 0) {
        _sendAccept();
      }
    }
    _listen(); // Mailboxes rotate with the clock.
  }

  Future<void> dispose() async {
    if (_state != CallState.idle) hangUp();
    _timer.cancel();
    await _sub.cancel();
    await _changes.close();
    _contacts.clear();
  }
}
