import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Opens a connection to [host] through a SOCKS5 proxy on this device, such as
/// Tor's. The proxy gets the name, so nothing is looked up outside Tor, and a
/// random login so that every connection uses its own route.
Future<Socket> connectSocks(int proxyPort, String host, int port) async {
  final socket =
      await Socket.connect(InternetAddress.loopbackIPv4, proxyPort);
  try {
    socket.setOption(SocketOption.tcpNoDelay, true);
    final t = _Tunnel(socket);
    final r = Random.secure();
    final login = [for (var i = 0; i < 16; i++) 97 + r.nextInt(26)];
    socket.add([5, 1, 2]);
    var m = await t.read(2);
    if (m[0] != 5 || m[1] != 2) throw const SocketException('SOCKS refused');
    socket.add([1, 16, ...login, 16, ...login]);
    m = await t.read(2);
    if (m[1] != 0) throw const SocketException('SOCKS login refused');
    final name = ascii.encode(host);
    if (name.isEmpty || name.length > 255) {
      throw const SocketException('bad host');
    }
    socket.add([5, 1, 0, 3, name.length, ...name, port >> 8, port & 255]);
    m = await t.read(4);
    if (m[1] != 0) throw SocketException('Tor could not connect (${m[1]})');
    final skip = switch (m[3]) {
      1 => 4,
      4 => 16,
      3 => (await t.read(1))[0],
      _ => throw const SocketException('bad SOCKS reply'),
    };
    await t.read(skip + 2);
    t.open();
    return t;
  } on Object {
    socket.destroy();
    rethrow;
  }
}

/// The proxy's socket after the SOCKS conversation has been read off it.
class _Tunnel extends Stream<Uint8List> implements Socket {
  _Tunnel(this._socket) {
    _sub = _socket.listen(_onData,
        onError: (Object e, StackTrace s) => _fail(e, s),
        onDone: () => _fail(const SocketException('closed'), null));
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _sub;
  final _out = StreamController<Uint8List>(sync: true);
  final _held = BytesBuilder();
  Completer<Uint8List>? _want;
  int _count = 0;
  bool _opened = false;
  Object? _error;

  Future<Uint8List> read(int n) {
    _count = n;
    final c = _want = Completer<Uint8List>();
    _give();
    return c.future;
  }

  void _give() {
    final w = _want;
    if (w == null) return;
    if (_held.length >= _count) {
      final all = _held.takeBytes();
      _held.add(Uint8List.sublistView(all, _count));
      _want = null;
      w.complete(Uint8List.sublistView(all, 0, _count));
    } else if (_error != null) {
      _want = null;
      w.completeError(_error!);
    }
  }

  void _onData(Uint8List d) {
    if (_opened) return _out.add(d);
    _held.add(d);
    _give();
  }

  void _fail(Object e, StackTrace? s) {
    _error = e;
    if (_opened) {
      if (s != null) _out.addError(e, s);
      _out.close();
    } else {
      _give();
    }
  }

  void open() {
    _opened = true;
    _out
      ..onPause = _sub.pause
      ..onResume = _sub.resume
      ..onCancel = _sub.cancel;
    if (_held.isNotEmpty) _out.add(_held.takeBytes());
    if (_error != null) _out.close();
  }

  @override
  StreamSubscription<Uint8List> listen(void Function(Uint8List)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      _out.stream.listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  Encoding get encoding => _socket.encoding;
  @override
  set encoding(Encoding e) => _socket.encoding = e;
  @override
  void add(List<int> data) => _socket.add(data);
  @override
  void addError(Object error, [StackTrace? s]) => _socket.addError(error, s);
  @override
  Future<void> addStream(Stream<List<int>> s) => _socket.addStream(s);
  @override
  void write(Object? o) => _socket.write(o);
  @override
  void writeAll(Iterable<Object?> o, [String sep = '']) =>
      _socket.writeAll(o, sep);
  @override
  void writeCharCode(int c) => _socket.writeCharCode(c);
  @override
  void writeln([Object? o = '']) => _socket.writeln(o);
  @override
  Future<void> flush() => _socket.flush();
  @override
  Future<void> close() => _socket.close();
  @override
  Future<void> get done => _socket.done;
  @override
  void destroy() => _socket.destroy();
  @override
  bool setOption(SocketOption o, bool on) => _socket.setOption(o, on);
  @override
  Uint8List getRawOption(RawSocketOption o) => _socket.getRawOption(o);
  @override
  void setRawOption(RawSocketOption o) => _socket.setRawOption(o);
  @override
  InternetAddress get address => _socket.address;
  @override
  InternetAddress get remoteAddress => _socket.remoteAddress;
  @override
  int get port => _socket.port;
  @override
  int get remotePort => _socket.remotePort;
}
