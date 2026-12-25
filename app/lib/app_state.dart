import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart' show randomBytes;
import 'package:path_provider/path_provider.dart';

import 'media.dart';
import 'store.dart';
import 'age.dart';
import 'theme.dart' show avatarNames, colours, iconLooks;
import 'theme.dart' as theme show tint;
import 'tor.dart';

/// Set when building: --dart-define=VIBEINSTANTCHAT_RELAY=wss://host/s1#key
const defaultRelay = String.fromEnvironment('VIBEINSTANTCHAT_RELAY');
const practiceId = 'practice';

class SecureStore implements SecretStore {
  static const _s = FlutterSecureStorage(
    iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
        synchronizable: false),
  );
  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
  @override
  Future<void> deleteAll() => _s.deleteAll();
}

/// iPhones keep an app's Keychain after it is deleted. A small file, which is
/// deleted with the app, shows whether the Keychain belongs to this install.
class InstallMarker {
  InstallMarker(this._store, this._folder);
  final SecretStore _store;
  final Future<Directory> Function() _folder;
  static const _key = 'i';

  Future<File> _file() async => File('${(await _folder()).path}/installed');

  /// Erases what a deleted copy of the app left behind.
  Future<void> check() async {
    // Without the key this is a new install, or an update from a version that
    // had no marker, whose data must stay.
    if (await _store.read(_key) != null && !(await _file()).existsSync()) {
      await _store.deleteAll();
    }
  }

  Future<void> write() async {
    final f = await _file();
    if (!f.existsSync()) {
      await f.parent.create(recursive: true);
      await f.writeAsString('');
    }
    // Last, so that the key never exists without the file.
    if (await _store.read(_key) == null) await _store.write(_key, '1');
  }
}

enum Gate { loading, unsafe, setup, locked, open }

class AppState extends ChangeNotifier {
  AppState({SecretStore? store, this.argonKiB = 65536, bool watchScreen = true})
      : store = store ?? SecureStore() {
    purchases.onChange = _onPurchases;
    if (Platform.isIOS) _marker = InstallMarker(this.store, getApplicationSupportDirectory);
    if (watchScreen && Platform.isIOS) {
      _screen = const EventChannel('vibeinstantchat/screen')
          .receiveBroadcastStream()
          .listen(_onScreen);
    }
  }

  final SecretStore store;
  final int argonKiB;
  static const _push = MethodChannel('vibeinstantchat/push');

  /// Android would need Google's service, which is not set up.
  bool get pushSupported => _screen != null;
  bool pushDenied = false;
  final _tor = TorService();
  String? _pushToken;
  StreamSubscription<Object?>? _screen;

  InstallMarker? _marker;

  Gate gate = Gate.loading;

  /// Whether vibeinstantchat opens with a password instead of a PIN.
  bool password = false;

  final purchases = Purchases();

  /// The home screen icon, null for the standard one.
  String? icon;

  /// Signs of a jailbreak or of injected code.
  List<String> problems = const [];
  Timer? _patrol;

  /// Closes the app if this phone cannot be trusted. Returns true if it is fine.
  Future<bool> checkPhone() async {
    try {
      problems = await const MethodChannel('vibeinstantchat/integrity').invokeListMethod<String>('check') ?? const [];
    } on MissingPluginException {
      problems = const []; // Tests.
    }
    if (problems.isEmpty) return true;
    lock();
    gate = Gate.unsafe;
    notifyListeners();
    return false;
  }

  void _onPurchases() {
    _applyPurchases();
    notifyListeners();
  }

  void _applyPurchases() {
    final v = _vault;
    if (v == null) return;
    v.data.quota.upgrades = purchases.plus ? 1 : 0;
    final look = v.data.look;
    theme.tint = colours[purchases.looks ? look : null] ?? colours.values.first;
  }

  Future<void> setLook(String name) async {
    data.look = name == colours.keys.first ? null : name;
    _onPurchases();
    await _vault!.save();
  }

  static const _icons = MethodChannel('vibeinstantchat/icon');

  Future<void> setIcon(String name) async {
    final value = name == iconLooks.first.name ? null : 'Icon$name';
    try {
      await _icons.invokeMethod<void>('set', value);
      icon = value;
    } on PlatformException {
      // iOS says so itself.
    }
    notifyListeners();
  }
  bool captured = false;
  Vault? _vault;
  RelayTransport? _relay;
  Messenger? _real, _practice, _bot;
  final _subs = <StreamSubscription<Object?>>[];

  VaultData get data => _vault!.data;
  List<Contact> get contacts => _vault?.data.contacts ?? const [];
  String get relayUrl => _vault?.data.relay ?? defaultRelay;
  RelayAddress? get relayAddress => RelayAddress.parse(relayUrl);
  bool get ultra => _vault?.data.ultra ?? false;

  /// What the home page says about the connection.
  String get status {
    final a = relayAddress;
    if (a == null) return relayUrl.isEmpty ? 'No relay set' : 'Relay link needs replacing';
    if (ultra && a.onion == null) return 'This relay does not support Ultra Secure';
    if (!ultra && a.url == null) return 'This relay needs Ultra Secure';
    if (!online) return ultra ? 'Connecting through Tor…' : 'Connecting…';
    final left = '${data.quota.remaining(DateTime.now())} messages left today';
    return ultra ? 'Ultra Secure · $left' : left;
  }
  bool get online => _real?.online ?? false;

  /// Whichever messenger is busy; the practice one is fully offline.
  Messenger? get active =>
      _practice != null && _practice!.state != CallState.idle ? _practice : _real;

  String avatarOf(String? id) => id == practiceId
      ? '🤖'
      : contacts.where((c) => c.id == id).map((c) => c.avatar).firstOrNull ?? '🙂';

  String nameOf(String? id) =>
      id == practiceId ? 'Practice' : avatarNames[avatarOf(id)] ?? 'Contact';

  Future<void> load() async {
    if (!await checkPhone()) return;
    // Left over only if the app was stopped while using the camera.
    unawaited(sweepCamera());
    unawaited(purchases.refresh());
    try {
      icon = await _icons.invokeMethod<String>('get');
    } on MissingPluginException {
      // Tests.
    }
    await _marker?.check();
    password = await Vault.asksPassword(store);
    gate = await Vault.exists(store) ? Gate.locked : Gate.setup;
    notifyListeners();
  }

  Future<void> createPin(String pin, {bool password = false}) async =>
      _open(await Vault.create(store, pin,
          data: VaultData(newcomer: true), memoryKiB: argonKiB, password: password));

  Future<bool> isMainPin(String pin) => _vault!.matches(pin);

  Future<void> changePin(String pin, {required bool password}) async {
    await _vault!.change(pin, password: password);
    this.password = password;
    notifyListeners();
  }

  Future<void> unlock(String pin) async {
    try {
      _open(await Vault.unlock(store, pin, memoryKiB: argonKiB));
    } on UnlockException catch (e) {
      if (e.reason == UnlockFailure.wiped) {
        gate = Gate.setup;
        password = false;
        unawaited(_forgetPush());
        unawaited(_forgetTor());
        notifyListeners();
      }
      rethrow;
    }
  }

  void _open(Vault v) {
    _vault = v;
    password = v.password;
    gate = Gate.open;
    unawaited(_marker?.write());
    _applyPurchases();
    _patrol = Timer.periodic(const Duration(seconds: 30), (_) => unawaited(checkPhone()));
    _connect();
    final hub = LoopbackHub(), secret = randomBytes(32);
    _practice = Messenger(hub.connect())
      ..setContacts({practiceId: PairKeys(secret, 0)});
    _bot = Messenger(hub.connect())..setContacts({'you': PairKeys(secret, 1)});
    _subs.add(_practice!.changes.listen((_) => notifyListeners()));
    _subs.add(_bot!.changes.listen((_) => _runBot(_bot!)));
    unawaited(_syncPush());
    // Also covers a wiped app: no sign of Tor may stay behind.
    if (!ultra) unawaited(_forgetTor());
    notifyListeners();
  }

  Future<void> _forgetTor() async {
    if (TorService.supported) await _tor.forget();
  }

  void _connect() {
    final address = relayAddress;
    if (address == null) return;
    try {
      _relay = WebSocketRelay(address, torPort: ultra ? _tor.port : null);
    } on ArgumentError {
      return; // [status] explains why.
    }
    connectTo(_relay!);
  }

  @visibleForTesting
  void connectTo(RelayTransport relay) {
    _relay = relay;
    _real = Messenger(relay, onNewSecret: _onNewSecret);
    _syncContacts();
    _subs.add(_real!.changes.listen((_) => notifyListeners()));
    _subs.add(_relay!.online.listen((on) {
      if (on) unawaited(_syncPush());
      notifyListeners();
    }));
  }

  /// Every conversation replaces the secret shared with that person.
  void _onNewSecret(String id, PairKeys used, Uint8List next) {
    final c = contacts.where((c) => c.id == id).firstOrNull;
    if (c == null) return;
    c.rotate(used, next);
    unawaited(_contactsChanged());
  }

  void _syncContacts() =>
      _real?.setContacts({for (final c in contacts) c.id: c.keys});

  /// Asks the relay to notify this phone about calls while vibeinstantchat is closed.
  Future<void> _syncPush() async {
    final v = _vault;
    if (!pushSupported || v == null) return;
    // Also covers a wiped app: the old registration must not keep ringing.
    if (!v.data.push || v.data.ultra || contacts.isEmpty) return _forgetPush();
    try {
      _pushToken ??= await _push.invokeMethod<String>('register');
      pushDenied = false;
    } on PlatformException {
      pushDenied = true;
    }
    if (!identical(v, _vault)) return;
    // The setting or contacts may have changed while iOS was asking.
    if (!v.data.push || v.data.ultra || contacts.isEmpty) return _forgetPush();
    final token = _pushToken;
    if (token != null && online) {
      final now = DateTime.now();
      _relay!.registerPush(token, [for (final c in contacts) ...c.keys.bellsToRegister(now)]);
    }
    notifyListeners();
  }

  Future<void> _forgetPush() async {
    if (!pushSupported) return;
    final token = _pushToken;
    _pushToken = null;
    if (token != null && online) _relay?.registerPush(token, const []);
    // iOS then drops anything still sent to this phone, relay or no relay.
    await _push.invokeMethod<void>('unregister');
  }

  Future<void> setPush(bool on) async {
    data.push = on;
    notifyListeners();
    await _vault!.save();
    await _syncPush();
  }

  /// Switches between Tor without notifications and an ordinary connection.
  Future<void> setUltra(bool on) async {
    // Tell the relay to forget this phone's token while still connected.
    if (on) await _forgetPush();
    data.ultra = on;
    notifyListeners();
    await _vault!.save();
    await _reconnect();
    if (!on) await _forgetTor();
    await _syncPush();
  }

  void _runBot(Messenger bot) {
    if (bot.state == CallState.incoming) {
      Timer(const Duration(seconds: 1), bot.accept);
    } else if (bot.state == CallState.live) {
      final c = bot.conversation!;
      const lines = [
        'Hey! I live inside your phone, so nothing here touches the internet.',
        'Everything we say stays here until one of us leaves.',
        'Then it is gone, and nobody can get it back.',
        'Now go and meet someone.',
      ];
      var next = 0, seen = 0;
      void say() {
        if (next < lines.length) c.sendText(lines[next++]);
      }

      Timer(const Duration(seconds: 1), say);
      c.changes.listen((_) {
        final n = c.messages.where((m) => !m.mine).map((m) => m.id).lastOrNull;
        if (n != null && n >= seen) {
          seen = n + 1;
          Timer(const Duration(milliseconds: 1200), say);
        }
      });
    }
  }

  bool call(String id) => (id == practiceId ? _practice : _real)?.call(id) ?? false;

  Future<void> finishTutorial() async {
    if (!data.newcomer) return;
    data.newcomer = false;
    notifyListeners();
    await _vault!.save();
  }

  /// Starts the pretend conversation.
  Future<void> practise() {
    call(practiceId);
    return finishTutorial();
  }

  bool callGroup(List<String> ids) => _real?.callGroup(ids) ?? false;

  /// Null on success, otherwise what to tell the user.
  String? sendText(String text) => utf8.encode(text).length >= maxPayloadBytes
      ? 'That message is too long.'
      : _count((c) => c.sendText(text));

  /// A photo or video counts as one message. Wipes [bytes].
  String? sendMedia(MediaKind kind, Uint8List bytes) {
    final e = bytes.length > maxMediaBytes(kind)
        ? 'That is too large. Try a shorter one.'
        : _count((c) => c.sendMedia(kind, bytes));
    bytes.fillRange(0, bytes.length, 0);
    return e;
  }

  String? _count(bool Function(Conversation c) send) {
    final m = active, c = m?.conversation;
    if (c == null) return 'The conversation has ended.';
    if (!m!.online) return 'You are offline.';
    if (identical(m, _practice)) {
      return send(c) ? null : 'Not sent. Try again.';
    }
    final now = DateTime.now();
    if (data.quota.remaining(now) == 0) {
      return purchases.plus
          ? 'You have used all ${data.quota.limit} messages for today.'
          : 'You have used all ${data.quota.limit} messages for today. vibeinstantchat Plus doubles that.';
    }
    if (!send(c)) return 'Not sent. Try again in a moment.';
    data.quota.take(now);
    unawaited(_vault!.save());
    notifyListeners();
    return null;
  }

  Future<void> addContact(PairResult r, String avatar) async {
    data.contacts.add(Contact(
        id: base64.encode(randomBytes(12)),
        secret: r.secret,
        role: r.role,
        avatar: avatar));
    await _contactsChanged();
  }

  Future<void> setAvatar(Contact c, String avatar) async {
    c.avatar = avatar;
    await _contactsChanged();
  }

  /// Conversations during which nudity was allowed. It starts with the next
  /// one, so that nobody can be talked into it on the spot.
  final _tooSoon = Expando<Set<String>>();

  /// The person in a conversation between two, if they are a real contact.
  Contact? _only(Conversation c) =>
      c.group || identical(active, _practice) ? null : contacts.where((p) => p.id == active?.peer).firstOrNull;

  /// Whether Apple said this person is under 18, within the last half year.
  bool get isMinor => data.minorUntil?.isAfter(DateTime.now()) ?? false;

  @visibleForTesting
  Future<Age> Function() askPhone = askAge;

  /// Replaced in tests.
  Future<bool> Function() canAskPhone = canAskAge;

  /// How long to wait when only the person's own word says they are an adult.
  static const ownWordWait = Duration(hours: 24);

  /// Asked every time someone wants to allow nudity.
  Future<Age> checkAge() async {
    final age = await askPhone();
    if (age == Age.minor && _vault != null) {
      data.minorUntil = DateTime.now().add(const Duration(days: 182));
      for (final p in contacts) {
        if (p.nudity != null) p.nudity = false;
      }
      await _vault!.save();
      notifyListeners();
    }
    return age;
  }

  bool allowsNudity(Conversation c) {
    final p = _only(c);
    return p != null &&
        !isMinor &&
        p.nudity == true &&
        !(p.nudityFrom?.isAfter(DateTime.now()) ?? false) &&
        !(_tooSoon[c]?.contains(p.id) ?? false);
  }

  /// The person to ask about, once ever. Until they choose otherwise, and if
  /// they just close the question, the answer is no.
  Contact? askAboutNudity(Conversation c) {
    final p = _only(c);
    if (p == null || p.nudity != null || isMinor) return null;
    unawaited(setNudity(p, false));
    return p;
  }

  Future<void> setNudity(Contact p, bool allow, {bool ownWord = false}) async {
    p.nudity = allow = allow && !isMinor;
    p.nudityFrom = allow && ownWord ? DateTime.now().add(ownWordWait) : null;
    final c = active?.conversation;
    if (allow && c != null) (_tooSoon[c] ??= {}).add(p.id);
    await _vault!.save();
    notifyListeners();
  }

  Future<void> removeContact(Contact c) async {
    data.contacts.remove(c);
    c.forget();
    await _contactsChanged();
  }

  Future<void> _contactsChanged() async {
    _syncContacts();
    unawaited(_syncPush());
    await _vault!.save();
    notifyListeners();
  }

  /// False if it is the same as the main PIN.
  Future<bool> setDuressPin(String? pin) => _vault!.setDuressPin(pin);

  /// Null restores the built-in relay. Throws ArgumentError on a bad address.
  Future<void> setRelay(String? url) async {
    if (url != null) {
      final a = RelayAddress.parse(url);
      if (a == null) throw ArgumentError(url);
      url = a.link;
    }
    data.relay = url;
    await _vault!.save();
    await _reconnect();
  }

  Future<void> _reconnect() async {
    await _real?.dispose();
    await _relay?.close();
    _real = null;
    _relay = null;
    if (_vault == null) return;
    _connect();
    notifyListeners();
  }

  /// Ends any conversation and forgets the keys. Used when leaving the app.
  void lock() {
    if (gate != Gate.open) return;
    _patrol?.cancel();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    final real = _real, relay = _relay;
    unawaited(() async {
      await real?.dispose();
      await relay?.close();
      if (TorService.supported) await _tor.stop();
    }());
    unawaited(_practice?.dispose());
    unawaited(_bot?.dispose());
    _real = _practice = _bot = null;
    _relay = null;
    _vault?.lock();
    _vault = null;
    theme.tint = colours.values.first;
    gate = Gate.locked;
    notifyListeners();
  }

  Future<void> eraseEverything() async {
    final v = _vault;
    unawaited(_forgetPush());
    lock();
    await v?.erase();
    password = false;
    await _forgetTor();
    gate = Gate.setup;
    notifyListeners();
  }

  void _onScreen(Object? event) {
    if (event == 'screenshot') {
      active?.conversation?.reportScreenshot();
    } else {
      captured = event == 'captured';
      notifyListeners();
    }
  }

  @override
  void dispose() {
    lock();
    unawaited(_screen?.cancel());
    super.dispose();
  }
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child})
      : super(notifier: state);
  static AppState of(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
  static AppState read(BuildContext c) =>
      c.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
