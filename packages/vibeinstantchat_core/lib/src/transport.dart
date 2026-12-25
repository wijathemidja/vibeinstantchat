import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'mailbox.dart';
import 'seal.dart';
import 'socks.dart';
import 'util.dart';

/// Every relayed frame is exactly this long, whatever it contains.
const frameBytes = 8192;
const _idBytes = 32;

/// [key] is set if the relay keeps the frame until it is confirmed.
typedef Delivery = ({String mailbox, Uint8List frame, Uint8List? key});

/// How the relay calls a frame that waits. Only its two ends can work it out.
Uint8List frameKey(Uint8List mailbox, Uint8List frame) =>
    blake2b(concat([mailbox, frame]));

enum ReplyKind { hello, stored, refused }

typedef RelayReply = ({ReplyKind kind, Uint8List id});

abstract interface class RelayTransport {
  Stream<Delivery> get deliveries;
  Stream<bool> get online;
  bool get isOnline;

  /// Replaces the full set of mailboxes being listened to.
  void listen(Iterable<Uint8List> mailboxes);

  /// Returns false when offline. Frames are never queued.
  bool publish(Uint8List mailbox, Uint8List frame);

  /// Leaves a frame that waits for a day or a week until someone confirms it.
  /// The answer comes through [replies]. False when offline.
  bool store(Uint8List mailbox, Uint8List frame, {required bool week});
  void confirm(List<Uint8List> keys);
  Stream<RelayReply> get replies;

  /// Asks which run of the relay this is. A new one has lost all that waited.
  void hello();

  /// Asks the relay to notify whoever registered [id], if they are away.
  void bell(Uint8List id);

  /// Replaces what should notify this phone. No ids turns notifications off.
  void registerPush(String token, List<Uint8List> ids);
  Future<void> close();
}

/// In-process relay for tests and the practice contact.
class LoopbackHub {
  final _clients = <LoopbackTransport>{};
  final bells = <String>[];
  final waiting = <String, Delivery>{};
  Uint8List _run = randomBytes(32);
  bool full = false;

  /// Forgets what waits, like a relay that was switched off and on.
  void restart() {
    waiting.clear();
    _run = randomBytes(32);
  }
  bool Function(Delivery d)? drop;

  LoopbackTransport connect() => LoopbackTransport._(this);

  void _publish(Uint8List id, Uint8List frame) {
    final d = (
      mailbox: mailboxKey(id),
      frame: Uint8List.fromList(frame),
      key: null
    );
    if (drop?.call(d) ?? false) return;
    for (final c in _clients.toList()) {
      if (c._ids.contains(d.mailbox)) c._in.add(d);
    }
  }
}

class LoopbackTransport implements RelayTransport {
  LoopbackTransport._(this._hub) {
    _hub._clients.add(this);
  }
  final LoopbackHub _hub;
  Set<String> _ids = {};
  final _in = StreamController<Delivery>.broadcast();

  @override
  Stream<Delivery> get deliveries => _in.stream;
  final _replies = StreamController<RelayReply>.broadcast();
  final _online = StreamController<bool>.broadcast();
  bool _on = true;

  /// Pretends to lose or regain the connection.
  set connected(bool on) {
    _on = on;
    final ids = _ids;
    _ids = {};
    _online.add(on);
    if (on) _open(ids);
    if (!on) _ids = ids;
  }

  void _open(Set<String> next) {
    final old = _ids;
    _ids = next;
    for (final d in _hub.waiting.values.toList()) {
      if (next.contains(d.mailbox) && !old.contains(d.mailbox)) _in.add(d);
    }
  }

  @override
  Stream<bool> get online => _online.stream;
  @override
  bool get isOnline => _on;
  @override
  void listen(Iterable<Uint8List> m) {
    final next = m.map(mailboxKey).toSet();
    _on ? _open(next) : _ids = next;
  }

  @override
  Stream<RelayReply> get replies => _replies.stream;
  @override
  void hello() => _replies.add((kind: ReplyKind.hello, id: _hub._run));
  @override
  bool store(Uint8List mailbox, Uint8List frame, {required bool week}) {
    if (!_on) return false;
    final key = frameKey(mailbox, frame), name = mailboxKey(key);
    if (_hub.full) {
      _replies.add((kind: ReplyKind.refused, id: key));
      return true;
    }
    _replies.add((kind: ReplyKind.stored, id: key));
    if (_hub.waiting.containsKey(name)) return true;
    final d = (
      mailbox: mailboxKey(mailbox),
      frame: Uint8List.fromList(frame),
      key: key
    );
    if (_hub.drop?.call(d) ?? false) return true;
    _hub.waiting[name] = d;
    for (final c in _hub._clients.toList()) {
      if (c._on && c._ids.contains(d.mailbox)) c._in.add(d);
    }
    return true;
  }

  @override
  void confirm(List<Uint8List> keys) {
    if (!_on) return;
    for (final k in keys) {
      _hub.waiting.remove(mailboxKey(k));
    }
  }

  @override
  bool publish(Uint8List mailbox, Uint8List frame) {
    _hub._publish(mailbox, frame);
    return true;
  }

  @override
  void bell(Uint8List id) => _hub.bells.add(mailboxKey(id));
  @override
  void registerPush(String token, List<Uint8List> ids) {}

  @override
  Future<void> close() async {
    _hub._clients.remove(this);
    await _in.close();
    await _replies.close();
    await _online.close();
  }
}

/// Used while no relay is set. Messages wait on this phone.
class NoRelay implements RelayTransport {
  @override
  Stream<Delivery> get deliveries => const Stream.empty();
  @override
  Stream<bool> get online => const Stream.empty();
  @override
  Stream<RelayReply> get replies => const Stream.empty();
  @override
  bool get isOnline => false;
  @override
  void listen(Iterable<Uint8List> mailboxes) {}
  @override
  bool publish(Uint8List mailbox, Uint8List frame) => false;
  @override
  bool store(Uint8List mailbox, Uint8List frame, {required bool week}) => false;
  @override
  void confirm(List<Uint8List> keys) {}
  @override
  void hello() {}
  @override
  void bell(Uint8List id) {}
  @override
  void registerPush(String token, List<Uint8List> ids) {}
  @override
  Future<void> close() async {}
}

/// Default port of the relay binary.
const relayPort = 8787;

/// True for this device and private IPv4 addresses, written as numbers. Names
/// are refused because whoever runs DNS decides where they lead.
bool isHomeAddress(String host) {
  if (host == 'localhost') return true;
  final ip = InternetAddress.tryParse(host);
  if (ip == null || ip.type != InternetAddressType.IPv4) return false;
  final b = ip.rawAddress;
  return b[0] == 127 ||
      b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] < 32) ||
      (b[0] == 192 && b[1] == 168);
}

/// Where a relay is. A link looks like
///
///     wss://door.example.com/s1?onion=abc...xyz.onion#KEY
///
/// KEY is the fingerprint of the relay's key and turns on the sealed layer.
/// The onion address leads to the same relay through Tor. A home network
/// relay needs neither.
class RelayAddress {
  RelayAddress._(this.link, this.url, this.onion, this.key);

  final String link;

  /// Null if the relay can only be reached through Tor.
  final Uri? url;
  final Uri? onion;
  final String? key;

  static final _keyShape = RegExp(r'^[A-Za-z0-9_-]{43}$');
  static final _onionShape = RegExp(r'^[a-z2-7]{56}\.onion$');

  /// Reads what a person typed. A bare home address such as 192.168.1.20 gets
  /// the usual port and path. Null if it is not an acceptable relay.
  static RelayAddress? parse(String typed) {
    final t = typed.trim();
    final bare = t.contains('://') ? null : Uri.tryParse('ws://$t');
    if (bare != null && isHomeAddress(bare.host)) {
      final u = Uri(
          scheme: 'ws',
          host: bare.host,
          port: bare.hasPort ? bare.port : relayPort,
          path: '/v1');
      return RelayAddress._('$u', u, null, null);
    }
    final u = Uri.tryParse(t);
    if (u == null || u.host.isEmpty || u.userInfo.isNotEmpty) return null;
    final key = u.hasFragment ? u.fragment : null;
    if (key != null && !_keyShape.hasMatch(key)) return null;
    final direct = Uri(
        scheme: u.scheme,
        host: u.host,
        port: u.hasPort ? u.port : null,
        path: u.path.length > 1 ? u.path : (key == null ? '/v1' : '/s1'));
    Uri? onion;
    if (u.host.endsWith('.onion')) {
      if (u.scheme != 'ws' || !_onionShape.hasMatch(u.host)) return null;
      onion = direct;
    } else {
      // Without TLS, others on the network can see the traffic pattern and
      // mailbox ids. That is accepted at home only.
      final home = u.scheme == 'ws' && isHomeAddress(u.host);
      // Everything else crosses the internet and has to be sealed.
      if (!home && (u.scheme != 'wss' || key == null)) return null;
      final o = u.queryParameters['onion'];
      if (o != null) {
        if (!_onionShape.hasMatch(o)) return null;
        onion = Uri(scheme: 'ws', host: o, path: '/s1');
      }
    }
    // Tor's own encryption is not post-quantum, so the sealed layer is a must.
    if (onion != null && key == null) return null;
    return RelayAddress._(t, onion == direct ? null : direct, onion, key);
  }
}

/// WebSocket client. With [torPort] it uses only Tor and never falls back to an
/// ordinary connection. Wire format: op byte, then
/// 1 subscribe: ids | 2 unsubscribe: ids | 3 publish/deliver: id, frame |
/// 4 register push: replace flag, token length, token, ids | 5 bell: id |
/// 6, 7 leave for a day or a week: id, frame | 8 confirm: keys | 9 hello.
/// The relay answers 6 deliver what waited | 9 its run | 10 stored: key |
/// 11 refused: key.
class WebSocketRelay implements RelayTransport {
  WebSocketRelay(this.address, {this.torPort})
      : _url = torPort == null ? address.url : address.onion {
    if (_url == null) {
      throw ArgumentError(torPort == null
          ? 'this relay needs Tor'
          : 'this relay has no onion address');
    }
    final port = torPort;
    if (port != null) {
      _client.connectionFactory = (uri, _, _) async => ConnectionTask.fromSocket(
          // Dart gives port 0 when a ws:// link does not name one.
          connectSocks(await port(), uri.host, uri.port == 0 ? 80 : uri.port),
          () {});
    }
    // Never read a proxy from the environment.
    _client.findProxy = null;
    unawaited(_run());
  }

  final RelayAddress address;

  /// Starts Tor if needed and gives the port of its local SOCKS proxy.
  final Future<int> Function()? torPort;
  final Uri? _url;
  final _client = HttpClient();
  Seal? _seal;
  final _in = StreamController<Delivery>.broadcast();
  final _online = StreamController<bool>.broadcast();
  final _replies = StreamController<RelayReply>.broadcast();
  final _ids = <String, Uint8List>{};
  WebSocket? _ws;
  var _closed = false;
  Completer<void>? _wake;

  @override
  Stream<Delivery> get deliveries => _in.stream;
  @override
  Stream<bool> get online => _online.stream;
  @override
  bool get isOnline => _ws != null;

  Future<void> _run() async {
    var backoff = 1;
    while (!_closed) {
      WebSocket? ws;
      try {
        // Starting Tor for the first time can take a while.
        await torPort?.call();
        // Compression is off: it would leak plaintext-dependent sizes.
        final c = ws = await WebSocket.connect(_url.toString(),
                customClient: _client,
                compression: CompressionOptions.compressionOff)
            .timeout(Duration(seconds: torPort == null ? 10 : 90));
        if (_closed) return;
        c.pingInterval = Duration(seconds: torPort == null ? 20 : 45);
        final messages = StreamIterator<Object?>(c);
        Future<Uint8List> read() async {
          if (!await messages.moveNext().timeout(const Duration(seconds: 30))) {
            throw const ProtocolException('closed');
          }
          return Uint8List.fromList(messages.current! as List<int>);
        }

        final key = address.key;
        if (key != null) _seal = await Seal.connect(key, read, c.add);
        if (_closed) return;
        _ws = c;
        backoff = 1;
        _sendIds(1, _ids.values);
        _online.add(true);
        while (await messages.moveNext()) {
          final m = Uint8List.fromList(messages.current! as List<int>);
          _receive(_seal?.open(m) ?? m);
        }
      } catch (_) {
        // Deliberately not logged; retried below.
      } finally {
        unawaited(ws?.close());
        _seal?.dispose();
        _seal = null;
      }
      final was = _ws != null;
      _ws = null;
      if (_closed) return;
      if (was) _online.add(false);
      _wake = Completer<void>();
      await _wake!.future
          .timeout(Duration(seconds: backoff), onTimeout: () {});
      backoff = (backoff * 2).clamp(1, 30);
    }
  }

  void _send(Uint8List m) {
    final ws = _ws;
    if (ws == null) return;
    ws.add(_seal?.seal(m) ?? m);
  }

  void _receive(Uint8List m) {
    if (m.length == 1 + _idBytes) {
      final kind = switch (m[0]) {
        9 => ReplyKind.hello,
        10 => ReplyKind.stored,
        11 => ReplyKind.refused,
        _ => null,
      };
      if (kind != null) {
        _replies.add((kind: kind, id: Uint8List.sublistView(m, 1)));
      }
    }
    if (m.length != 1 + _idBytes + frameBytes || m[0] != 3 && m[0] != 6) return;
    final id = Uint8List.sublistView(m, 1, 1 + _idBytes);
    final frame = Uint8List.sublistView(m, 1 + _idBytes);
    _in.add((
      mailbox: mailboxKey(id),
      frame: frame,
      key: m[0] == 6 ? frameKey(id, frame) : null,
    ));
  }

  void _sendIds(int op, Iterable<Uint8List> ids) {
    final list = ids.toList();
    for (var i = 0; i < list.length; i += 128) {
      final b = BytesBuilder()..addByte(op);
      list.skip(i).take(128).forEach(b.add);
      _send(b.takeBytes());
    }
  }

  @override
  void listen(Iterable<Uint8List> mailboxes) {
    final next = {for (final m in mailboxes) mailboxKey(m): m};
    final added = [
      for (final e in next.entries)
        if (!_ids.containsKey(e.key)) e.value
    ];
    final removed = [
      for (final e in _ids.entries)
        if (!next.containsKey(e.key)) e.value
    ];
    _ids
      ..clear()
      ..addAll(next);
    if (_ws == null) return;
    _sendIds(1, added);
    _sendIds(2, removed);
  }

  @override
  bool publish(Uint8List mailbox, Uint8List frame) => _frame(3, mailbox, frame);

  @override
  bool store(Uint8List mailbox, Uint8List frame, {required bool week}) =>
      _frame(week ? 7 : 6, mailbox, frame);

  @override
  void confirm(List<Uint8List> keys) => _sendIds(8, keys);
  @override
  void hello() => _send(Uint8List.fromList([9]));
  @override
  Stream<RelayReply> get replies => _replies.stream;

  bool _frame(int op, Uint8List mailbox, Uint8List frame) {
    if (_ws == null || frame.length != frameBytes) return false;
    final b = BytesBuilder()
      ..addByte(op)
      ..add(mailbox)
      ..add(frame);
    _send(b.takeBytes());
    return true;
  }

  @override
  void bell(Uint8List id) => _send(Uint8List.fromList([5, ...id]));

  @override
  void registerPush(String token, List<Uint8List> ids) {
    final t = token.codeUnits;
    for (var i = 0; i == 0 || i < ids.length; i += 128) {
      final b = BytesBuilder()
        ..add([4, i == 0 ? 1 : 0, t.length])
        ..add(t);
      ids.skip(i).take(128).forEach(b.add);
      _send(b.takeBytes());
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    _wake?.complete();
    await _ws?.close();
    _client.close(force: true);
    await _replies.close();
    await _in.close();
    await _online.close();
  }
}
