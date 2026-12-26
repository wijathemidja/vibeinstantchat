import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluez/bluez.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

const usage = '''
Lets this PC act as the second phone, for testing instantchat.

  dart run pc_peer pair                 Pair over Bluetooth. Tap Show on the phone first.
  dart run pc_peer chat --relay URL     Chat with the paired phone. Both need the same relay.
                                        The link is remembered.
  dart run pc_peer chat                 Same, through the remembered relay.
  dart run pc_peer chat --lan           Same, and also run a relay on this PC for the home network.
  dart run pc_peer chat --onion         Same, but reachable from anywhere through Tor, for testing
                                        Ultra Secure. Needs tor installed.
  dart run pc_peer forget               Delete the saved test contact.

  --contact FILE   Use a different contact file.
  --tor PORT       Reach the relay through the Tor proxy on this port.
  --close          Only accept a phone that is very near.
''';

Future<void> main(List<String> args) async {
  String? option(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  final data = Platform.environment['XDG_DATA_HOME'] ?? '${Platform.environment['HOME']}/.local/share';
  final file = File(option('--contact') ?? '$data/vibeinstantchat-pc-peer/contact.json');
  final saved = File('$data/vibeinstantchat-pc-peer/relay.txt');
  try {
    switch (args.firstOrNull) {
      case 'pair':
        await pair(file, args.contains('--close') ? -60 : -127);
      case 'chat' when option('--relay') != null:
        final link = RelayAddress.parse(option('--relay')!);
        if (link == null) throw 'That is not a relay link.';
        await saved.parent.create(recursive: true);
        await saved.writeAsString(option('--relay')!);
        await chat(file, link, torPort: int.tryParse(option('--tor') ?? ''));
      case 'chat' when args.contains('--lan'):
        await lanChat(file);
      case 'chat' when args.contains('--onion'):
        await onionChat(file, Directory('$data/vibeinstantchat-pc-peer'));
      case 'chat' when saved.existsSync():
        final link = RelayAddress.parse(saved.readAsStringSync().trim());
        if (link == null) throw 'The remembered relay link is damaged. Use --relay once.';
        await chat(file, link, torPort: int.tryParse(option('--tor') ?? ''));
      case 'forget':
        if (file.existsSync()) file.deleteSync();
        await FileThreadStore.clear(chats(file));
        print('Forgotten.');
      default:
        print(usage);
        exitCode = 64;
    }
  } on Object catch (e) {
    stderr.writeln('Failed: $e');
    exitCode = 1;
  }
  exit(exitCode); // Bluetooth and stdin would otherwise keep running.
}

Future<void> pair(File file, int minRssi) async {
  final client = BlueZClient();
  await client.connect();
  final adapter = client.adapters.where((a) => a.powered).firstOrNull;
  if (adapter == null) throw 'Bluetooth is off or missing.';
  final service = BlueZUUID.fromString(pairingServiceUuid);
  final characteristic = BlueZUUID.fromString(pairingCharacteristicUuid);

  // rssi is 0 for devices remembered from an earlier scan.
  bool inRange(BlueZDevice d) => d.rssi != 0 && d.rssi >= minRssi;

  // BlueZ does not refresh the advertised services of a phone that is also
  // paired in the system settings, so those have to be asked directly.
  bool knownPhone(BlueZDevice d) => d.paired && d.icon == 'phone' && inRange(d);

  Future<BlueZGattCharacteristic?> open(BlueZDevice d) async {
    await d.connect().timeout(const Duration(seconds: 15));
    // For a known phone, BlueZ first shows a saved list that may be out of
    // date. The live one has settled once the packet size is negotiated.
    for (var i = 0; i < 80; i++) {
      final ch = d.gattServices
          .where((s) => s.uuid == service)
          .expand((s) => s.characteristics)
          .where((c) => c.uuid == characteristic)
          .firstOrNull;
      if (i >= 15 && ch != null && d.servicesResolved && (ch.mtu ?? 0) > 23) return ch;
      if (!d.connected) return null;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return null;
  }

  /// Forgets phones met only for this test. Never touches real pairings.
  Future<void> release(BlueZDevice d) async {
    try {
      await d.disconnect();
      if (!d.paired) await adapter.removeDevice(d);
    } on Object {
      // Already gone.
    }
  }

  print('On the phone: Add someone nearby, then Show. Searching for up to 90 seconds...');
  await adapter.setDiscoveryFilter(transport: 'le', duplicateData: true);
  // Each app is found by its own number, so another one would go unnoticed.
  final otherApp = BlueZUUID.fromString('6d696e75-7465-4d00-8a01-000000000001');
  var hinted = false;
  PairResult? result;
  final tried = <String, int>{};
  final clock = Stopwatch()..start();
  while (result == null && clock.elapsed < const Duration(seconds: 90)) {
    BlueZDevice? candidate;
    await adapter.startDiscovery();
    try {
      for (var i = 0; i < 25 && candidate == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        if (!hinted && client.devices.any((d) => inRange(d) && d.uuids.contains(otherApp))) {
          hinted = true;
          print('A phone nearby is showing minute or minutex, which this tool cannot pair with.\n'
              'Run it from ~/vibeminute/tools/pc_peer instead.');
        }
        candidate = client.devices
                .where((d) => inRange(d) && d.uuids.contains(service))
                .firstOrNull ??
            // Give an ordinary advertisement two seconds first.
            (i < 10
                ? null
                : client.devices
                    .where((d) => knownPhone(d) && (tried[d.address] ?? 0) < 8)
                    .firstOrNull);
      }
    } finally {
      await adapter.stopDiscovery();
    }
    if (candidate == null) continue;
    tried[candidate.address] = (tried[candidate.address] ?? 0) + 1;
    print('Found ${candidate.paired ? '"${candidate.alias}", already paired with this PC' : 'a phone'}'
        ' (${candidate.rssi} dBm). Connecting...');
    try {
      final ch = await open(candidate);
      if (ch == null) {
        print('  instantchat is not showing on it yet. Trying again.');
      } else {
        result = await exchange(ch);
      }
    } on Object catch (e) {
      print('  Did not finish: $e\n  Trying again. If the phone shows an error, tap Show again.');
      if (candidate.paired) {
        print('  This phone is also paired with the PC in the Bluetooth settings, which often causes this.\n'
            '  If it keeps failing, forget the PC on the phone, remove the phone here, then run pair again:\n'
            '    bluetoothctl remove ${candidate.address}');
      }
    }
    await release(candidate);
  }
  await client.close();
  if (result == null) {
    throw 'Could not pair. In instantchat, tap Add someone nearby, then Show, and keep it on screen.';
  }

  print('\n    ${result.code.substring(0, 3)} ${result.code.substring(3)}\n');
  stdout.write('Does the phone show the same code? [y/N] ');
  if (stdin.readLineSync()?.trim().toLowerCase() != 'y') {
    print('Not saved. Tap "They are different" on the phone.');
    return;
  }
  await save(file, result);
  print('Paired. On the phone, tap "They match" and pick an avatar.');
}

Future<PairResult> exchange(BlueZGattCharacteristic ch) async {
  // 3 bytes of each packet are Bluetooth overhead; 512 is the hard limit.
  final size = ((ch.mtu ?? 23) - 3).clamp(20, 512);
  print('  Connected, $size bytes per packet. Exchanging keys...');
  final link = PacketLink(
      (p) => ch.writeValue(p, type: BlueZGattCharacteristicWriteType.request), size);
  final sub = ch.propertiesChanged.listen((names) {
    if (names.contains('Value')) link.onPacket(Uint8List.fromList(ch.value));
  });
  try {
    // iPhones remember subscriptions for paired devices and then do not tell
    // the app about them, so switch it off and on to make sure it hears.
    await ch.startNotify();
    await ch.stopNotify();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await ch.startNotify();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final r = await Pairing.initiate(link);
    // Let the last packet land before hanging up.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    return r;
  } finally {
    await sub.cancel();
  }
}

/// The key to the saved chat is stored unencrypted, readable only by this user.
Future<void> save(File file, PairResult r) async {
  await file.parent.create(recursive: true);
  if (file.existsSync()) file.deleteSync();
  await FileThreadStore.clear(chats(file));
  file.createSync();
  final chmod = await Process.run('chmod', ['600', file.path]);
  if (chmod.exitCode != 0) throw 'Could not protect ${file.path}';
  final key = randomBytes(32);
  file.writeAsStringSync(jsonEncode({'key': base64.encode(key)}));
  await chats(file).create();
  final app = Threads(NoRelay(), FileThreadStore(chats(file), key));
  await app.open();
  await app.add('phone', r.secret, r.role);
  await app.dispose();
}

Directory chats(File file) => Directory('${file.path}.chats');

/// Runs the relay from this repository on the home network only.
Future<void> lanChat(File file) async {
  // Only real network cards have a device entry; VPNs and Docker do not.
  final ip = [
    for (final n in await NetworkInterface.list(type: InternetAddressType.IPv4))
      if (Directory('/sys/class/net/${n.name}/device').existsSync())
        for (final a in n.addresses)
          if (isHomeAddress(a.address)) a.address
  ].firstOrNull;
  if (ip == null) throw 'Could not find a home network address.';
  await withRelay(['-addr', '$ip:$relayPort'], (_) async {
    print('\nOn the phone, open Settings > Relay and enter:  $ip\n'
        'If it will not connect, check that the firewall allows TCP port $relayPort.\n');
    await chat(file, RelayAddress.parse(ip)!);
  });
}

/// Builds and runs the relay in this repository while [body] runs. [body] gets
/// what it printed at the start.
Future<void> withRelay(List<String> args, Future<void> Function(String log) body) async {
  final source = Directory.fromUri(Platform.script.resolve('../../../relay'));
  final dir = await Directory.systemTemp.createTemp('vibeinstantchat-relay');
  Process? relay;
  try {
    final built = await Process.run('go', ['build', '-o', '${dir.path}/relay', '.'],
        workingDirectory: source.path);
    if (built.exitCode != 0) throw 'Could not build the relay: ${built.stderr}';
    relay = await Process.start('${dir.path}/relay', args);
    final log = StringBuffer();
    final done = relay.stderr.transform(utf8.decoder).forEach(log.write);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    unawaited(relay.exitCode.then((_) async {
      await done;
      print('! relay stopped: $log');
    }));
    await body('$log');
  } finally {
    relay?.kill();
    await dir.delete(recursive: true);
  }
}

/// Runs the relay as a Tor onion service. Its address and key are kept in
/// [data], so the link stays the same next time.
Future<void> onionChat(File file, Directory data) async {
  if (!file.existsSync()) throw 'Not paired yet. Run: dart run pc_peer pair';
  final socket = await ServerSocket.bind('127.0.0.1', 0);
  final port = socket.port;
  await socket.close();
  final onion = Directory('${data.path}/onion');
  for (final d in [onion, Directory('${data.path}/tor')]) {
    await d.create(recursive: true);
    await Process.run('chmod', ['700', d.path]); // Tor insists.
  }
  await withRelay(['-addr', '127.0.0.1:$port', '-seal-key', '${data.path}/relay.key'], (log) async {
    final key = RegExp(r'/s1#(\S+)').firstMatch(log)?.group(1);
    if (key == null) throw 'The relay did not start: $log';
    final Process tor;
    try {
      // Its own settings file, so the system's Tor settings play no part.
      final rc = File('${data.path}/torrc');
      await rc.writeAsString('SocksPort 0\n'
          '__OwningControllerProcess $pid\n' // Quit when this tool does.
          'DataDirectory "${data.path}/tor"\n'
          'HiddenServiceDir "${onion.path}"\n'
          'HiddenServicePort 80 127.0.0.1:$port\n');
      tor = await Process.start(Platform.environment['TOR'] ?? 'tor', ['-f', rc.path]);
    } on ProcessException {
      throw 'Tor is not installed. On Arch or CachyOS: sudo pacman -S tor';
    }
    try {
      print('Starting Tor...');
      final ready = Completer<void>();
      tor.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
        if (l.contains('Bootstrapped 100%') && !ready.isCompleted) ready.complete();
        if (l.contains('[err]')) print('! tor: $l');
      });
      unawaited(tor.exitCode.then((_) {
        if (!ready.isCompleted) ready.completeError('Tor stopped.');
      }));
      await ready.future.timeout(const Duration(seconds: 90),
          onTimeout: () => throw 'Tor could not connect. This network may block it.');
      final host = File('${onion.path}/hostname').readAsStringSync().trim();
      print('\nOn the phone, open Settings > Relay and paste this link, then turn on Ultra Secure:\n\n'
          '  ws://$host/s1#$key\n\n'
          'The first connection can take a minute or two.\n');
      await chat(file, RelayAddress.parse('ws://127.0.0.1:$port/s1#$key')!);
    } finally {
      tor.kill();
    }
  });
}

/// Opens a photo or video in ffplay if it is installed, from a file in memory
/// that is then deleted. Its own limit does not close photos, so
/// timeout does, even if this tool quits.
Future<void> show(Threads app, ChatMessage m) async {
  final name = m.mediaKind.name, bytes = await app.openMedia(m);
  if (bytes == null) return print('* $name could not be opened');
  print('phone: [$name, ${bytes.length ~/ 1024} KB]');
  final dir = Directory('/dev/shm').createTempSync('vibeinstantchat-');
  try {
    final f = File('${dir.path}/$name')..writeAsBytesSync(bytes);
    final shown = await Process.run('timeout', [
      '-k', '1', '10', 'ffplay',
      '-loglevel', 'quiet', '-window_title', 'instantchat', '-x', '480', //
      if (m.mediaKind == MediaKind.video) '-autoexit' else ...['-loop', '0'], '-t', '10', f.path,
    ]);
    if (shown.exitCode == 127) print('  (install ffmpeg to see it)');
  } on ProcessException {
    print('  (the timeout command is missing)');
  } finally {
    dir.deleteSync(recursive: true);
  }
}

Future<void> chat(File file, RelayAddress link, {int? torPort}) async {
  if (!file.existsSync()) throw 'Not paired yet. Run: dart run pc_peer pair';
  final key = (jsonDecode(file.readAsStringSync()) as Map<String, dynamic>)['key'] as String?;
  if (key == null) throw 'Paired with an older version. Remove the PC on the phone and pair again.';
  final relay = WebSocketRelay(link, torPort: torPort == null ? null : () async => torPort);
  relay.online.listen((on) => print(on ? '* relay connected' : '* relay lost, retrying'));
  await chats(file).create();
  final app = Threads(relay, FileThreadStore(chats(file), base64.decode(key)));
  await app.open();
  var to = app['phone'];
  if (to == null) throw 'Not paired yet. Run: dart run pc_peer pair';
  print('Type to send. Commands: /photo FILE  /video FILE  /group (switch to the newest group)  '
      '/phone (switch back)  /quit');

  // What was there before is not shown again.
  final seen = {for (final t in app.list) for (final m in t.messages) if (m.read && m.complete) m.id};
  final states = <String, ChatState>{};
  void look() {
    for (final t in app.list) {
      for (final m in t.messages) {
        if (m.mine) {
          final s = m.state(DateTime.now()), before = states[m.id];
          states[m.id] = s;
          if (before != null && before != s) print('* ${m.isMedia ? m.mediaKind.name : 'message'} ${s.name}');
        } else if (m.complete && seen.add(m.id)) {
          final who = t.isGroup ? 'group, ${m.seat}' : 'phone';
          m.isMedia ? unawaited(show(app, m)) : print('$who: ${m.text}');
        }
      }
      if (t.unread > 0) app.markRead(t);
    }
  }

  look();
  app.changes.listen((_) => look());

  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    var result = SendResult.ok;
    switch (line.trim()) {
      case '':
        break;
      case '/quit':
        await app.dispose();
        await relay.close();
        return;
      case '/phone':
        to = app['phone'];
      case '/group':
        final g = app.list.where((t) => t.isGroup).firstOrNull;
        g == null ? print('! no group') : to = g;
      case final l when l.startsWith('/photo ') || l.startsWith('/video '):
        final kind = l.startsWith('/photo ') ? MediaKind.photo : MediaKind.video;
        final f = File(l.substring(7).trim());
        if (!f.existsSync()) {
          print('! no such file');
        } else if (!app.canSend(to!, kind)) {
          print('! not possible here');
        } else {
          result = await app.sendMedia(to, kind, f.readAsBytesSync());
        }
      default:
        result = await app.sendText(to!, line);
    }
    if (result != SendResult.ok) print('! not sent: ${result.name}');
  }
}
