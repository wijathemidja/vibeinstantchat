import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

final _service = UUID.fromString(pairingServiceUuid);
final _characteristic = UUID.fromString(pairingCharacteristicUuid);

class _Restarted implements Exception {
  const _Restarted();
}

/// Pairing over Bluetooth LE. iPhones do not let apps exchange data over NFC
/// with another phone, so closeness is enforced by signal strength, and the
/// spoken code is what actually proves who you connected to.
class BlePairing {
  /// Roughly touching distance. Radios differ, so tune this on real phones.
  static const minRssi = -50;

  final _subs = <StreamSubscription<Object?>>[];
  Future<void> Function()? _cleanup;
  final _cancelled = Completer<Never>();

  /// Called with a short description as pairing moves along.
  final void Function(String stage)? onStage;

  BlePairing({this.onStage}) {
    _cancelled.future.ignore();
  }

  Future<PairResult> show() => _guard(_show());
  Future<PairResult> scan() => _guard(_scan());

  Future<PairResult> _guard(Future<PairResult> work) async {
    work.ignore();
    try {
      return await Future.any([work, _cancelled.future]);
    } finally {
      await _stop();
    }
  }

  void cancel() {
    if (!_cancelled.isCompleted) {
      _cancelled.completeError(const ProtocolException('cancelled'));
    }
  }

  Future<void> _stop() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final c = _cleanup;
    _cleanup = null;
    try {
      await c?.call();
    } on Object {
      // The link may already be gone.
    }
  }

  static Future<void> _ready(BluetoothLowEnergyManager m) async {
    // iOS asks by itself, and reports "unauthorized" until the person answers.
    if (Platform.isAndroid && m.state == BluetoothLowEnergyState.unauthorized) {
      await m.authorize();
    }
    for (var i = 0; i < 150; i++) {
      if (m.state == BluetoothLowEnergyState.poweredOn) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw ProtocolException(switch (m.state) {
      BluetoothLowEnergyState.unauthorized =>
        'Allow Bluetooth for instantchat in your phone\'s settings, then try again.',
      BluetoothLowEnergyState.unsupported => 'This phone cannot pair over Bluetooth.',
      _ => 'Turn on Bluetooth and try again.',
    });
  }

  Future<PairResult> _show() async {
    final m = PeripheralManager();
    await _ready(m);
    final ch = GATTCharacteristic.mutable(
      uuid: _characteristic,
      properties: [
        GATTCharacteristicProperty.write,
        GATTCharacteristicProperty.indicate,
      ],
      permissions: [GATTCharacteristicPermission.write],
      descriptors: [],
    );
    Central? peer;
    PacketLink? link;
    var arrived = Completer<PacketLink>();

    void begin(Central c) {
      peer = c;
      link = PacketLink((p) async {
        final max = await m.getMaximumNotifyLength(c);
        for (var i = 0; i < p.length; i += max) {
          final end = i + max < p.length ? i + max : p.length;
          await m.notifyCharacteristic(c, ch, value: Uint8List.sublistView(p, i, end));
        }
      }, 512);
      if (arrived.isCompleted) arrived = Completer<PacketLink>();
      arrived.complete(link);
      onStage?.call('Connected. Exchanging keys…');
    }

    // One phone at a time. A new subscription from the same phone means it
    // started over, so drop whatever was half received.
    _subs.add(m.characteristicNotifyStateChanged.listen((e) {
      if (!e.state || e.characteristic.uuid != ch.uuid) return;
      if (peer == null || e.central == peer) {
        link?.fail(const _Restarted());
        begin(e.central);
      }
    }));
    _subs.add(m.characteristicWriteRequested.listen((e) async {
      // iOS stays silent about subscriptions it remembers from a paired
      // device, so the first write also counts as an arrival.
      if (peer == null) begin(e.central);
      if (e.central == peer) link!.onPacket(e.request.value);
      await m.respondWriteRequest(e.request);
    }));
    _cleanup = () async {
      await m.stopAdvertising();
      await m.removeAllServices();
    };
    await m.removeAllServices();
    await m.addService(GATTService(
        uuid: _service,
        isPrimary: true,
        includedServices: [],
        characteristics: [ch]));
    // No name and nothing identifying in the advertisement.
    await m.startAdvertising(Advertisement(serviceUUIDs: [_service]));
    onStage?.call('Visible. Now tap Find on the other phone and hold them together.');
    var replies = 0;
    while (true) {
      final current = await arrived.future;
      try {
        return await Pairing.respond(current, beforeReply: () {
          if (++replies > Pairing.maxReplies) {
            throw const ProtocolException('Too many tries. Make sure nobody else is trying to connect, then tap Show again.');
          }
        });
      } on _Restarted {
        continue;
      } on TimeoutException {
        // They gave up or walked away. Stay visible for another try.
        if (!identical(link, current)) continue;
        peer = null;
        link = null;
        arrived = Completer<PacketLink>();
        onStage?.call('Lost the other phone. Still visible, so try Find again.');
      }
    }
  }

  Future<PairResult> _scan() async {
    final m = CentralManager();
    await _ready(m);
    final found = Completer<Peripheral>();
    _subs.add(m.discovered.listen((e) {
      if (e.rssi >= minRssi && e.rssi < 0 && !found.isCompleted) {
        found.complete(e.peripheral);
      }
    }));
    _cleanup = m.stopDiscovery;
    await m.startDiscovery(serviceUUIDs: [_service]);
    onStage?.call('Looking. Make sure the other phone has tapped Show, and hold them together.');
    final peer = await found.future;
    onStage?.call('Found. Connecting…');
    await m.stopDiscovery();
    _cleanup = () => m.disconnect(peer);
    try {
      return await _exchange(m, peer, firstTry: true);
    } on ProtocolException {
      rethrow; // Something is wrong with what they sent, so do not go on.
    } on Object {
      if (_cancelled.isCompleted) rethrow;
    }
    // Phones that also met in the Bluetooth settings can start with details
    // from last time that are out of date. A new connection clears them.
    onStage?.call('No answer yet. Connecting again…');
    try {
      await m.disconnect(peer).timeout(const Duration(seconds: 3));
    } on Object {
      // It was already gone.
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (_cancelled.isCompleted) throw const ProtocolException('cancelled');
    return _exchange(m, peer, firstTry: false);
  }

  Future<PairResult> _exchange(CentralManager m, Peripheral peer, {required bool firstTry}) async {
    await m.connect(peer).timeout(const Duration(seconds: 15));
    try {
      await m.requestMTU(peer, mtu: 512);
    } on Object {
      // iOS negotiates this by itself.
    }
    final services = await m.discoverGATT(peer);
    final ch = services
        .firstWhere((s) => s.uuid == _service)
        .characteristics
        .firstWhere((c) => c.uuid == _characteristic);
    const type = GATTCharacteristicWriteType.withResponse;
    final link = PacketLink(
        (p) => m.writeCharacteristic(peer, ch, value: p, type: type),
        await m.getMaximumWriteLength(peer, type: type));
    final heard = m.characteristicNotified.listen((e) {
      if (e.peripheral == peer && e.characteristic.uuid == ch.uuid) {
        link.onPacket(e.value);
      }
    });
    _subs.add(heard);
    // Off and on again, because a phone may remember the last time and then
    // not tell the app on it that anyone is listening.
    const pause = Duration(milliseconds: 300);
    await m.setCharacteristicNotifyState(peer, ch, state: true);
    await m.setCharacteristicNotifyState(peer, ch, state: false);
    await Future<void>.delayed(pause);
    await m.setCharacteristicNotifyState(peer, ch, state: true);
    await Future<void>.delayed(pause);
    // Normally done in a second or two. The second try gets the full time.
    final hurry = firstTry
        ? Timer(const Duration(seconds: 10), () => link.fail(TimeoutException('no answer')))
        : null;
    try {
      final result = await Pairing.initiate(link);
      // Let the last packet land before hanging up.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      return result;
    } finally {
      hurry?.cancel();
      await heard.cancel();
    }
  }
}
