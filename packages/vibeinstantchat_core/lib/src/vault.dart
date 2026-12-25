import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'handshake.dart';
import 'quota.dart';
import 'util.dart';

/// Small key-value store backed by the Keychain / Keystore.
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> deleteAll();
}

class MemoryStore implements SecretStore {
  final data = <String, String>{};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> deleteAll() async => data.clear();
}

DateTime? _time(Object? ms) => ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms as int);

class Contact {
  Contact({
    required this.id,
    required this.secret,
    required this.role,
    required this.avatar,
    this.previous,
    this.nudity,
    this.nudityFrom,
  });
  final String id;
  Uint8List secret;

  /// The secret before [secret], see [PairKeys].
  Uint8List? previous;
  final int role;
  String avatar;

  /// Whether nudity is let through with this person. Null until asked.
  bool? nudity;

  /// When [nudity] starts to count, if that is later than at once.
  DateTime? nudityFrom;

  PairKeys get keys => PairKeys(secret, role,
      previous: previous == null ? null : PairKeys(previous!, role));

  /// Takes the new secret from a conversation held under [used].
  void rotate(PairKeys used, Uint8List next) {
    for (final s in [secret, ?previous]) {
      if (!identical(s, used.secret)) wipe(s);
    }
    secret = next;
    previous = used.secret;
  }

  void forget() {
    wipe(secret);
    if (previous != null) wipe(previous!);
  }

  Map<String, Object> toJson() => {
        'id': id,
        'secret': base64.encode(secret),
        if (previous != null) 'previous': base64.encode(previous!),
        'role': role,
        'avatar': avatar,
        'nudity': ?nudity,
        'nudityFrom': ?nudityFrom?.millisecondsSinceEpoch,
      };
  factory Contact.fromJson(Map<String, dynamic> j) => Contact(
      id: j['id'] as String,
      secret: base64.decode(j['secret'] as String),
      role: j['role'] as int,
      avatar: j['avatar'] as String,
      nudity: j['nudity'] as bool?,
      nudityFrom: _time(j['nudityFrom']),
      previous: j['previous'] == null
          ? null
          : base64.decode(j['previous'] as String));
}

class VaultData {
  VaultData({List<Contact>? contacts, Quota? quota, this.relay, this.push = true, this.ultra = false, this.look, this.minorUntil, this.newcomer = false})
      : contacts = contacts ?? [],
        quota = quota ?? Quota();
  final List<Contact> contacts;
  final Quota quota;
  String? relay;
  bool push;

  /// Reach the relay only through Tor, without notifications.
  bool ultra;

  /// Name of the chosen colour, null for the standard one.
  String? look;

  /// Set once the phone's maker says this person is under 18: nudity stays
  /// blocked, and is not offered, until then.
  DateTime? minorUntil;

  /// Has not seen the tutorial yet. Never set after a duress PIN, where being
  /// welcomed would show that everything was just erased.
  bool newcomer;

  Map<String, Object?> toJson() => {
        'contacts': [for (final c in contacts) c.toJson()],
        'quota': quota.toJson(),
        'relay': relay,
        'push': push,
        'ultra': ultra,
        'look': look,
        'minorUntil': ?minorUntil?.millisecondsSinceEpoch,
        if (newcomer) 'newcomer': true,
      };
  factory VaultData.fromJson(Map<String, dynamic> j) => VaultData(
      contacts: [for (final c in j['contacts'] as List) Contact.fromJson(c)],
      quota: Quota.fromJson(j['quota']),
      relay: j['relay'] as String?,
      push: j['push'] as bool? ?? true,
      ultra: j['ultra'] as bool? ?? false,
      look: j['look'] as String?,
      minorUntil: _time(j['minorUntil']),
      newcomer: j['newcomer'] == true);
}

enum UnlockFailure { wrongPin, throttled, wiped }

class UnlockException implements Exception {
  const UnlockException(this.reason, {this.wait = Duration.zero});
  final UnlockFailure reason;
  final Duration wait;
}

/// PIN-locked storage for contacts and settings. Never holds messages.
///
/// There are always two key slots: the PIN and the duress PIN. Without a
/// duress PIN the second slot is random bytes, so the stored data never shows
/// whether one is set.
class Vault {
  Vault._(this._store, this._key, this._salt, this._slots, this.data,
      this._memoryKiB, this._password);

  static const _blob = 'v', _tries = 't';
  static const minPin = 6, minPassword = 8, maxTries = 10;
  static const _slotPlain = 33;
  static const _slotBytes = nonceBytes + _slotPlain + macBytes;

  final SecretStore _store;
  final Uint8List _key, _salt;
  final List<Uint8List> _slots;
  final VaultData data;
  final int _memoryKiB;
  bool _password;

  /// Whether it opens with a password instead of a PIN. The duress code is
  /// always the same kind, so the lock screen never gives it away.
  bool get password => _password;

  static Future<bool> exists(SecretStore s) async =>
      await s.read(_blob) != null;

  /// Which kind of entry the lock screen has to show.
  static Future<bool> asksPassword(SecretStore s) async {
    final raw = await s.read(_blob);
    return raw != null && (jsonDecode(raw) as Map)['password'] == true;
  }

  static void _check(String pin, bool password) {
    if (pin.length < (password ? minPassword : minPin)) {
      throw ArgumentError('too short');
    }
  }

  static Future<Uint8List> _stretch(String pin, Uint8List salt, int mem) =>
      Isolate.run(() => argon2id(utf8Bytes(pin), salt, memoryKiB: mem));

  static Uint8List _slot(Uint8List pinKey, bool duress, Uint8List vaultKey) =>
      sealBox(pinKey, concat([[duress ? 1 : 0], vaultKey]), emptyBytes);

  static Future<Vault> create(SecretStore store, String pin,
      {VaultData? data, int memoryKiB = 65536, bool password = false}) async {
    _check(pin, password);
    final salt = randomBytes(16);
    return _fresh(store, await _stretch(pin, salt, memoryKiB), salt,
        data ?? VaultData(), memoryKiB, password);
  }

  static Future<Vault> _fresh(SecretStore store, Uint8List pinKey,
      Uint8List salt, VaultData data, int memoryKiB, bool password) async {
    final key = randomBytes(32);
    final v = Vault._(
        store,
        key,
        salt,
        [_slot(pinKey, false, key), randomBytes(_slotBytes)],
        data,
        memoryKiB,
        password);
    await v.save();
    await store.write(_tries, '0:0');
    return v;
  }

  /// Opening with the duress PIN erases everything and returns a new, empty
  /// vault under that PIN. Nothing tells the caller which one happened, and
  /// both take the same time: the slow step runs once either way.
  static Future<Vault> unlock(SecretStore store, String pin,
      {int Function() uptime = uptimeMs, int memoryKiB = 65536}) async {
    // Time since the phone started, because anyone can change the date.
    final t = uptime();
    final raw = await store.read(_blob);
    if (raw == null) throw const UnlockException(UnlockFailure.wiped);
    final tries = (await store.read(_tries) ?? '0:0').split(':');
    final failed = int.parse(tries[0]);
    var last = int.parse(tries[1]);
    final wait = failed < 4 ? 0 : (30000 << (failed - 4));
    if (t < last) {
      // The phone was restarted. Start the wait again.
      last = t;
      await store.write(_tries, '$failed:$t');
    }
    if (wait > 0 && last + wait > t) {
      throw UnlockException(UnlockFailure.throttled,
          wait: Duration(milliseconds: last + wait - t));
    }
    // Count the attempt first, so killing the app does not refund it.
    await store.write(_tries, '${failed + 1}:$t');

    final j = jsonDecode(raw) as Map<String, dynamic>;
    final salt = base64.decode(j['salt'] as String);
    final slots = [for (final s in j['slots'] as List) base64.decode(s)];
    final password = j['password'] == true;
    final pinKey = await _stretch(pin, salt, memoryKiB);
    Uint8List? opened;
    for (final s in slots) {
      opened = _tryOpen(pinKey, s) ?? opened;
    }
    if (opened == null) {
      if (failed + 1 >= maxTries) {
        await store.deleteAll();
        throw const UnlockException(UnlockFailure.wiped);
      }
      throw const UnlockException(UnlockFailure.wrongPin);
    }
    if (opened[0] == 1) {
      await store.deleteAll();
      return _fresh(store, pinKey, salt, VaultData(), memoryKiB, password);
    }
    final key = Uint8List.fromList(opened.sublist(1));
    final plain = openBox(key, base64.decode(j['data'] as String), salt);
    await store.write(_tries, '0:0');
    return Vault._(
        store,
        key,
        salt,
        slots,
        VaultData.fromJson(jsonDecode(utf8.decode(unpadLarge(plain)))),
        memoryKiB,
        password);
  }

  static Uint8List? _tryOpen(Uint8List pinKey, Uint8List slot) {
    try {
      return openBox(pinKey, slot, emptyBytes);
    } on CryptoException {
      return null;
    }
  }

  /// Whether [pin] is the main one.
  Future<bool> matches(String pin) async =>
      _tryOpen(await _stretch(pin, _salt, _memoryKiB), _slots[0]) != null;

  /// Replaces the main PIN or password. Always clears the duress one, so doing
  /// this never shows whether there was one.
  Future<void> change(String pin, {required bool password}) async {
    _check(pin, password);
    _slots[0] = _slot(await _stretch(pin, _salt, _memoryKiB), false, _key);
    _slots[1] = randomBytes(_slotBytes);
    _password = password;
    await save();
  }

  /// False if [pin] is also the main PIN. Null removes the duress PIN.
  Future<bool> setDuressPin(String? pin) async {
    if (pin == null) {
      _slots[1] = randomBytes(_slotBytes);
    } else {
      _check(pin, _password);
      final k = await _stretch(pin, _salt, _memoryKiB);
      if (_tryOpen(k, _slots[0]) != null) return false;
      // Carries a dummy key: the duress PIN can never reveal real data.
      _slots[1] = _slot(k, true, randomBytes(32));
    }
    await save();
    return true;
  }

  Future<void> save() => _store.write(
      _blob,
      jsonEncode({
        'salt': base64.encode(_salt),
        'password': _password,
        'slots': [for (final s in _slots) base64.encode(s)],
        'data': base64.encode(sealBox(
            _key, padLarge(utf8Bytes(jsonEncode(data.toJson()))), _salt)),
      }));

  Future<void> erase() async {
    lock();
    await _store.deleteAll();
  }

  void lock() {
    wipe(_key);
    for (final c in data.contacts) {
      c.forget();
    }
  }
}

/// Rounds up to 4 KiB so the size does not reveal the number of contacts.
Uint8List padLarge(Uint8List d) {
  final out = Uint8List(((d.length + 4 + 4095) ~/ 4096) * 4096);
  out.buffer.asByteData().setUint32(0, d.length);
  return out..setAll(4, d);
}

Uint8List unpadLarge(Uint8List p) =>
    Uint8List.sublistView(p, 4, 4 + ByteData.sublistView(p).getUint32(0));
