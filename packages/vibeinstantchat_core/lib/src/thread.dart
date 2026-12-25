import 'dart:convert';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'mailbox.dart';
import 'media.dart';
import 'ratchet.dart';
import 'util.dart';

/// Other people in a group.
const maxGuests = 7;

/// Mailboxes and notification ids change daily. A closed app has to register
/// the ids for its notifications in advance.
const dayPeriod = Duration(days: 1);

/// How long notifications keep working without opening the app.
const bellDays = 30;

/// The longest a message waits on the relay.
const longestWait = Duration(days: 7);

String hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List unhex(String s) => Uint8List.fromList([
      for (var i = 0; i + 1 < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16)
    ]);

/// [hidden] ones carry something for the app, such as an invitation.
enum ChatKind { text, photo, video, notice, hidden }

enum ChatState {
  /// Not on the relay yet.
  sending,

  /// On the relay, which holds it until the other phone has it.
  waiting,

  /// Saved on every other phone, and forgotten by the relay.
  delivered,

  /// Nobody collected it in time.
  failed,
}

/// How far a message got on its way to one person.
class Way {
  Way({this.done = false, this.run, this.until});
  bool done;

  /// Which run of the relay holds it. If the relay restarted, it is gone.
  String? run;
  DateTime? until;

  /// Handed over, but the relay has not answered.
  bool flying = false;

  Map<String, Object?> toJson() => {
        if (done) 'd': 1,
        'r': ?run,
        'u': ?until?.millisecondsSinceEpoch,
      };
  factory Way.fromJson(Map<String, dynamic> j) =>
      Way(done: j['d'] == 1, run: j['r'] as String?, until: _time(j['u']));
}

DateTime? _time(Object? ms) =>
    ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms as int);

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.kind,
    required this.at,
    this.seat,
    this.text = '',
    this.op = 0,
    this.body,
    this.timer = Duration.zero,
    this.expires,
    this.read = false,
    this.checked = false,
    this.gone = false,
    this.complete = true,
    this.mediaKey,
    this.size = 0,
    this.slot = 0,
    Map<int, Way>? ways,
  }) : ways = ways ?? {};

  final String id;
  final ChatKind kind;
  final DateTime at;

  /// Who wrote it, null for this phone.
  final int? seat;
  bool get mine => seat == null;
  final String text;

  /// For [ChatKind.hidden]: what it is, and what it carries.
  final int op;
  final Uint8List? body;

  /// How long it stays once read, zero for ever.
  final Duration timer;
  DateTime? expires;
  bool read;

  /// Whether this phone looked for nudity in it and found none.
  bool checked;

  /// Blocked and deleted, or removed to make room.
  bool gone;

  /// Whether a received photo or video is all here.
  bool complete;

  /// Encrypts the photo or video. Each has its own.
  Uint8List? mediaKey;
  final int size, slot;

  /// From 0 to 1, while a photo or video is moving.
  double progress = 0;

  /// For messages from this phone, by seat.
  final Map<int, Way> ways;

  bool get isMedia => kind == ChatKind.photo || kind == ChatKind.video;
  MediaKind get mediaKind =>
      kind == ChatKind.video ? MediaKind.video : MediaKind.photo;

  ChatState state(DateTime now) {
    if (ways.values.every((w) => w.done)) return ChatState.delivered;
    if (ways.values.any((w) => !w.done && !(w.until?.isAfter(now) ?? true))) {
      return ChatState.failed;
    }
    return ways.values.any((w) => !w.done && w.run == null)
        ? ChatState.sending
        : ChatState.waiting;
  }

  void forget() {
    if (mediaKey != null) wipe(mediaKey!);
    if (body != null) wipe(body!);
    mediaKey = null;
  }

  Map<String, Object?> toJson() => {
        'i': id,
        'k': kind.index,
        'a': at.millisecondsSinceEpoch,
        's': ?seat,
        if (text.isNotEmpty) 't': text,
        if (op != 0) 'o': op,
        if (body != null) 'b': base64.encode(body!),
        if (timer > Duration.zero) 'l': timer.inSeconds,
        'e': ?expires?.millisecondsSinceEpoch,
        if (read) 'r': 1,
        if (checked) 'c': 1,
        if (gone) 'g': 1,
        if (!complete) 'p': 1,
        if (mediaKey != null) 'm': base64.encode(mediaKey!),
        if (size > 0) 'z': size,
        if (slot > 0) 'n': slot,
        if (ways.isNotEmpty)
          'w': {for (final w in ways.entries) '${w.key}': w.value.toJson()},
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: j['i'] as String,
        kind: ChatKind.values[j['k'] as int],
        at: _time(j['a'])!,
        seat: j['s'] as int?,
        text: j['t'] as String? ?? '',
        op: j['o'] as int? ?? 0,
        body: j['b'] == null ? null : base64.decode(j['b'] as String),
        timer: Duration(seconds: j['l'] as int? ?? 0),
        expires: _time(j['e']),
        read: j['r'] == 1,
        checked: j['c'] == 1,
        gone: j['g'] == 1,
        complete: j['p'] != 1,
        mediaKey: j['m'] == null ? null : base64.decode(j['m'] as String),
        size: j['z'] as int? ?? 0,
        slot: j['n'] as int? ?? 0,
        ways: {
          for (final w in (j['w'] as Map<String, dynamic>? ?? {}).entries)
            int.parse(w.key): Way.fromJson(w.value as Map<String, dynamic>)
        },
      );
}

/// Another person in a chat, and the keys shared with them.
class Peer {
  Peer._(this.seat, this.role, this._address, this.ratchet,
      {this.contact, this.left = false, List<String>? owed})
      : owed = owed ?? [];

  /// The secret came from pairing, or from whoever made the group. It is only
  /// a beginning: from the first reply on, keys come from fresh ML-KEM secrets
  /// that it cannot give away.
  factory Peer.begin(Uint8List secret, int role, {int seat = 1, String? contact}) =>
      Peer._(seat, role, kdf(secret, 'thread-address'),
          Ratchet.fromSecret(secret, role), contact: contact);

  final int seat, role;
  final Uint8List _address;
  final Ratchet ratchet;

  /// The contact this is, null for someone in a group never met.
  final String? contact;
  bool left;

  /// Messages they have not been told arrived.
  final List<String> owed;
  bool telling = false;

  MailboxSchedule _schedule(String label, int role) =>
      MailboxSchedule(kdf(_address, label, [[role]]), dayPeriod);
  late final _inbox = _schedule('thread-inbox', role);
  late final _outbox = _schedule('thread-inbox', 1 - role);
  late final _bell = _schedule('thread-bell', role);
  late final _theirBell = _schedule('thread-bell', 1 - role);

  Uint8List outbox(DateTime now) => _outbox.current(now);
  Uint8List theirBell(DateTime now) => _theirBell.current(now);

  /// Goes back as far as something may have waited.
  List<Uint8List> inboxes(DateTime now) => [
        for (var i = -longestWait.inDays - 1; i <= 1; i++)
          _inbox.idFor(_inbox.epoch(now) + i)
      ];
  List<Uint8List> bells(DateTime now) => [
        for (var i = -1; i <= bellDays; i++)
          _bell.idFor(_bell.epoch(now) + i)
      ];

  void forget() {
    wipe(_address);
    ratchet.dispose();
  }

  Map<String, Object?> toJson() => {
        'seat': seat,
        'role': role,
        'address': base64.encode(_address),
        'ratchet': ratchet.toJson(),
        'contact': ?contact,
        if (left) 'left': true,
        if (owed.isNotEmpty) 'owed': owed,
      };
  factory Peer.fromJson(Map<String, dynamic> j) => Peer._(
      j['seat'] as int,
      j['role'] as int,
      base64.decode(j['address'] as String),
      Ratchet.fromJson(j['ratchet'] as Map<String, dynamic>),
      contact: j['contact'] as String?,
      left: j['left'] == true,
      owed: (j['owed'] as List?)?.cast<String>().toList());
}

/// A chat with one person or a group. Saved on this phone, encrypted.
class Thread {
  Thread(this.id, this.peers,
      {this.contact,
      List<ChatMessage>? all,
      List<String>? seen,
      this.timer = Duration.zero,
      this.leaving = false,
      required this.made})
      : all = all ?? [],
        seen = seen ?? [];

  final String id;

  /// The person this chat is with, null for a group.
  final String? contact;
  bool get isGroup => contact == null;
  final List<Peer> peers;
  final DateTime made;

  /// Includes hidden ones, oldest first.
  final List<ChatMessage> all;
  Iterable<ChatMessage> get messages =>
      all.where((m) => m.kind != ChatKind.hidden);

  /// Messages that arrived before, so that a repeated one is not shown twice.
  final List<String> seen;

  /// How long new messages stay once read, zero for ever.
  Duration timer;

  /// Left by this phone, but the others have not all been told.
  bool leaving;

  Peer? peer(int seat) => peers.where((p) => p.seat == seat).firstOrNull;
  Iterable<Peer> get here => peers.where((p) => !p.left);
  ChatMessage? get last => messages.lastOrNull;
  int get unread => all
      .where((m) => !m.mine && !m.read && m.kind != ChatKind.notice)
      .length;
  DateTime get active => last?.at ?? made;

  void forget() {
    for (final p in peers) {
      p.forget();
    }
    for (final m in all) {
      m.forget();
    }
    all.clear();
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'contact': ?contact,
        'made': made.millisecondsSinceEpoch,
        'peers': [for (final p in peers) p.toJson()],
        'messages': [for (final m in all) m.toJson()],
        'seen': seen,
        'timer': timer.inSeconds,
        if (leaving) 'leaving': true,
      };
  factory Thread.fromJson(Map<String, dynamic> j) => Thread(
      j['id'] as String,
      [for (final p in j['peers'] as List) Peer.fromJson(p)],
      contact: j['contact'] as String?,
      made: _time(j['made'])!,
      all: [for (final m in j['messages'] as List) ChatMessage.fromJson(m)],
      seen: (j['seen'] as List).cast<String>().toList(),
      timer: Duration(seconds: j['timer'] as int),
      leaving: j['leaving'] == true);
}
