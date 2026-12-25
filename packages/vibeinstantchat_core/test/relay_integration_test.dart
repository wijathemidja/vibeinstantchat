@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';
import 'package:test/test.dart';

late Directory dir;

/// Starts the real Go binary on a free port.
Future<({int port, String log})> serve(List<String> args) async {
  final socket = await ServerSocket.bind('127.0.0.1', 0);
  final port = socket.port;
  await socket.close();
  final p =
      await Process.start('${dir.path}/relay', ['-addr', '127.0.0.1:$port', ...args]);
  addTearDown(p.kill);
  final log = StringBuffer();
  final ready = Completer<void>();
  p.stderr.transform(utf8.decoder).listen((t) {
    log.write(t);
    if ('$log'.contains(' on 127') && !ready.isCompleted) ready.complete();
  });
  await ready.future.timeout(const Duration(seconds: 10));
  return (port: port, log: '$log');
}

Future<void> until(bool Function() ok) async {
  for (var i = 0; i < 100 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  expect(ok(), isTrue);
}

RelayAddress at(String s) => RelayAddress.parse(s)!;

/// Two phones ring, talk and hang up.
Future<void> converse(WebSocketRelay ta, WebSocketRelay tb) async {
  final secret = randomBytes(32);
  final a = Messenger(ta)..setContacts({'b': PairKeys(secret, 0)});
  final b = Messenger(tb)..setContacts({'a': PairKeys(secret, 1)});
  await until(() => ta.isOnline && tb.isOnline);
  // A big registration, sent in several parts, must not upset the relay.
  final now = DateTime.now();
  tb.registerPush('ab' * 32, [
    for (var i = 0; i < 20; i++)
      ...PairKeys(randomBytes(32), 1).bellsToRegister(now)
  ]);
  a.call('b');
  await until(() => b.state == CallState.incoming);
  expect(ta.isOnline && tb.isOnline, isTrue);
  b.accept();
  await until(() => a.state == CallState.live && b.state == CallState.live);
  expect(a.conversation!.sendText('héllo 👋'), isTrue);
  await until(() => b.conversation!.messages.isNotEmpty);
  expect(b.conversation!.messages.single.text, 'héllo 👋');
  b.hangUp();
  await until(() => a.state == CallState.idle);
  await a.dispose();
  await b.dispose();
  await ta.close();
  await tb.close();
}

/// A stand-in for Tor: sends every connection to [target] and notes the names
/// and logins it was given.
Future<({int port, List<String> hosts, Set<String> logins})> fakeTor(
    int target) async {
  final server = await ServerSocket.bind('127.0.0.1', 0);
  addTearDown(server.close);
  final hosts = <String>[], logins = <String>{};
  server.listen((c) async {
    final up = await Socket.connect('127.0.0.1', target);
    var step = 0;
    c.listen((d) {
      switch (step++) {
        case 0:
          c.add([5, 2]);
        case 1:
          logins.add(ascii.decode(d.sublist(2, 18)));
          c.add([1, 0]);
        case 2:
          final end = 5 + d[4];
          hosts.add('${ascii.decode(d.sublist(5, end))}:${d[end] * 256 + d[end + 1]}');
          c.add([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
          up.listen(c.add, onDone: c.destroy, onError: (_) => c.destroy());
        default:
          up.add(d);
      }
    }, onDone: up.destroy, onError: (_) => up.destroy());
  });
  return (port: server.port, hosts: hosts, logins: logins);
}

/// Runs two clients through the real Go relay.
void main() {
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('vibeinstantchat');
    final built = await Process.run('go', ['build', '-o', '${dir.path}/relay', '.'],
        workingDirectory: '../../relay');
    expect(built.exitCode, 0, reason: '${built.stderr}');
  });
  tearDownAll(() => dir.delete(recursive: true));

  String keyIn(String log) => RegExp(r'/s1#(\S+)').firstMatch(log)!.group(1)!;

  test('conversation through a home relay', () async {
    final r = await serve([]);
    final url = at('127.0.0.1:${r.port}');
    await converse(WebSocketRelay(url), WebSocketRelay(url));
  });

  test('conversation through the front door, and past it through Tor', () async {
    final r = await serve(['-seal-key', '${dir.path}/k1']);
    final door = await serve(['-front', 'ws://127.0.0.1:${r.port}/s1']);
    final key = keyIn(r.log), onion = '${'a' * 56}.onion';
    final tor = await fakeTor(r.port);
    final link = at('ws://127.0.0.1:${door.port}/s1?onion=$onion#$key');
    await converse(WebSocketRelay(link),
        WebSocketRelay(link, torPort: () async => tor.port));
    expect(tor.hosts, ['$onion:80']);
    final again = WebSocketRelay(link, torPort: () async => tor.port);
    await until(() => again.isOnline);
    await again.close();
    expect(tor.logins, hasLength(2), reason: 'each connection has its own route');
  });

  test('refuses a relay with a different key', () async {
    final r = await serve(['-seal-key', '${dir.path}/k2']);
    final t = WebSocketRelay(at('ws://127.0.0.1:${r.port}/s1#${'A' * 43}'));
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(t.isOnline, isFalse);
    await t.close();
  });

  test('Tor mode never connects directly', () async {
    final r = await serve([]);
    expect(
        () => WebSocketRelay(at('127.0.0.1:${r.port}'), torPort: () async => 1),
        throwsArgumentError);
    expect(() => WebSocketRelay(at('ws://${'a' * 56}.onion#${'A' * 43}')),
        throwsArgumentError);
    // Tor fails to start: stay offline.
    final t = WebSocketRelay(
        at('ws://127.0.0.1:${r.port}/s1?onion=${'a' * 56}.onion#${'A' * 43}'),
        torPort: () async => throw const SocketException('no'));
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(t.isOnline, isFalse);
    await t.close();
  });

  test('allows unencrypted relays only on a home network', () {
    String? p(String s) => RelayAddress.parse(s)?.url?.toString();
    expect(p('192.168.1.20'), 'ws://192.168.1.20:8787/v1');
    expect(p(' 10.0.0.5:9000 '), 'ws://10.0.0.5:9000/v1');
    expect(p('ws://172.16.0.1:8787/v1'), 'ws://172.16.0.1:8787/v1');
    expect(p('wss://relay.example.com#${'K' * 43}'), 'wss://relay.example.com/s1');
    for (final bad in [
      'wss://relay.example.com/v1', '', 'hello', '8.8.8.8', 'ws://8.8.8.8/v1', 'ws://172.32.0.1/v1',
      'ws://192.169.0.1/v1', 'ws://192.168.1.20.evil.com/v1',
      'ws://example.com/v1', 'ws://192.168.1.20@evil.com/v1', 'http://192.168.1.20/', 'wss://',
    ]) {
      expect(p(bad), isNull, reason: bad);
    }
  });

  test('relay links', () {
    final onion = '${'b' * 56}.onion', key = 'K' * 43;
    final l = at('wss://door.example.com/s1?onion=$onion#$key');
    expect('${l.url}', 'wss://door.example.com/s1');
    expect('${l.onion}', 'ws://$onion/s1');
    expect(l.key, key);
    final only = at('ws://$onion#$key');
    expect(only.url, isNull);
    expect('${only.onion}', 'ws://$onion/s1');
    for (final bad in [
      'ws://$onion/s1', // no key
      'wss://door.example.com/s1?onion=$onion',
      'wss://door.example.com/s1?onion=evil.com#$key',
      'wss://door.example.com/s1#short',
      'ws://${'b' * 55}.onion/s1#$key',
    ]) {
      expect(RelayAddress.parse(bad), isNull, reason: bad);
    }
  });
}
