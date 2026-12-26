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
  AppState({SecretStore? store, this.chatStore, this.argonKiB = 65536, bool watchScreen = true})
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

  /// Replaces the files in tests.
  final ThreadStore Function(Uint8List key)? chatStore;
  static const _push = MethodChannel('vibeinstantchat/push');

  /// Android would need Google's service, which is not set up.
  bool get pushSupported => _screen != null;
  bool pushDenied = false;
  final _tor = TorService();
  String? _pushToken;
  StreamSubscription<Object?>? _screen;

  InstallMarker? _marker;

  Gate gate = Gate.loading;

  /// Whether instantchat opens with a password instead of a PIN.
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
    chats?.limits = purchases.plus ? WaitLimits.plus : WaitLimits.free;
    v.data.quota.upgrades = purchases.level;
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
  /// Null for a moment after unlocking, while they are read.
  Threads? chats;
  Threads? _practice, _bot;
  final _subs = <StreamSubscription<Object?>>[];
  Future<void> _closing = Future.value();

  /// The chat on screen, for telling the other person about screenshots.
  String? viewing;

  Threads? chatsOf(String id) => id == practiceId ? _practice : chats;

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
    if (chats?.relayTooOld ?? false) return 'This relay cannot hold messages';
    if (chats?.relayFull ?? false) return 'The relay is full. Your messages will be sent later.';
    final waiting = chats?.waiting ?? 0;
    final left = waiting > 0
        ? '$waiting waiting to be delivered'
        : '${data.quota.remaining(DateTime.now())} messages left today';
    return ultra ? 'Ultra Secure · $left' : left;
  }
  bool get online => _relay?.isOnline ?? false;

  Contact? contactOf(Thread t) => contacts.where((c) => c.id == t.contact).firstOrNull;

  String avatarOf(String? id) => id == practiceId
      ? '🤖'
      : contacts.where((c) => c.id == id).map((c) => c.avatar).firstOrNull ?? '🙂';

  /// The name this person was given here, if any.
  String? givenName(String? id) => contacts.where((c) => c.id == id).firstOrNull?.name;

  /// Also for people who cannot see the avatar.
  String nameOf(String? id) =>
      givenName(id) ??
      (id == practiceId ? 'Practice' : avatarNames[avatarOf(id)] ?? 'Contact');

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
        await _clearFiles();
        unawaited(_forgetPush());
        unawaited(_forgetTor());
        notifyListeners();
      }
      rethrow;
    }
  }

  Future<Directory> _folder() async => Directory('${(await getApplicationSupportDirectory()).path}/chats');

  Future<void> _clearFiles() async {
    await _closing;
    if (chatStore == null) await FileThreadStore.clear(await _folder());
  }

  Future<ThreadStore> _openStore(Vault v) async {
    var key = v.data.chatKey;
    if (key == null) {
      // A new vault. Whatever is left belongs to one that was erased.
      await _clearFiles();
      key = v.data.chatKey = randomBytes(32);
      await v.save();
    }
    if (chatStore != null) return chatStore!(key);
    final folder = await _folder();
    await folder.create(recursive: true);
    if (Platform.isIOS) {
      await const MethodChannel('vibeinstantchat/files').invokeMethod<void>('protect', folder.path);
    }
    return FileThreadStore(folder, key);
  }

  Future<void> _open(Vault v) async {
    _vault = v;
    password = v.password;
    gate = Gate.open;
    unawaited(_marker?.write());
    _applyPurchases();
    _patrol = Timer.periodic(const Duration(seconds: 30), (_) => unawaited(checkPhone()));
    notifyListeners();
    await _connect();
    unawaited(_syncPush());
    // Also covers a wiped app: no sign of Tor may stay behind.
    if (!ultra) unawaited(_forgetTor());
  }

  Future<void> _forgetTor() async {
    if (TorService.supported) await _tor.forget();
  }

  Future<void> _connect() async {
    final address = relayAddress;
    RelayTransport relay = NoRelay();
    if (address != null) {
      try {
        relay = WebSocketRelay(address, torPort: ultra ? _tor.port : null);
      } on ArgumentError {
        // [status] explains why.
      }
    }
    await connectTo(relay);
  }

  @visibleForTesting
  Future<void> connectTo(RelayTransport relay) async {
    _disconnect();
    final v = _vault;
    if (v == null) return;
    _relay = relay;
    _subs.add(relay.online.listen((on) {
      if (on) unawaited(_syncPush());
      notifyListeners();
    }));
    // The last one may still be writing.
    await _closing;
    if (!identical(relay, _relay)) return;
    final store = await _openStore(v);
    if (!identical(relay, _relay)) return store.close();
    final c = Threads(relay, store);
    await c.open();
    if (!identical(relay, _relay)) return c.dispose();
    // Without its keys a person cannot be reached: they have to meet again.
    data.contacts.removeWhere((p) => c[p.id] == null);
    chats = c;
    _applyPurchases();
    _subs.add(c.changes.listen((_) => notifyListeners()));
    unawaited(_syncPush());
    notifyListeners();
  }

  void _disconnect() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    final old = chats, relay = _relay, before = _closing;
    chats = null;
    _relay = null;
    if (old == null && relay == null) return;
    // Forgets the keys in memory at once, and then finishes writing.
    final done = old?.dispose();
    _closing = () async {
      await before;
      await done;
    }();
    // Saying goodbye can take seconds on a bad network. Nothing waits for it.
    unawaited(relay?.close());
  }

  /// Asks the relay to notify this phone about messages while instantchat is closed.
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
    if (token != null && online && chats != null) {
      _relay!.registerPush(token, chats?.bells() ?? const []);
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

  /// Starts a pretend chat that never leaves the phone.
  Future<void> practise() async {
    stopPractice();
    final hub = LoopbackHub(), secret = randomBytes(32);
    final me = _practice = Threads(hub.connect(), MemoryThreadStore());
    final bot = _bot = Threads(hub.connect(), MemoryThreadStore());
    await me.open();
    await bot.open();
    await me.add(practiceId, Uint8List.fromList(secret), 0);
    final chat = await bot.add('you', secret, 1);
    me.changes.listen((_) => notifyListeners());
    const lines = [
      'Hey! I live inside your phone, so nothing here touches the internet.',
      'You can write to people at any time. If they are away, your message waits for them, locked.',
      'Chats are saved on this phone, and only your PIN opens them.',
      'Now go and meet someone.',
    ];
    var next = 0, heard = 0;
    void say() {
      if (next < lines.length && identical(bot, _bot)) unawaited(bot.sendText(chat, lines[next++]));
    }

    Timer(const Duration(seconds: 1), say);
    bot.changes.listen((_) {
      final n = chat.messages.where((m) => !m.mine).length;
      if (n > heard) {
        heard = n;
        Timer(const Duration(milliseconds: 1200), say);
      }
    });
    notifyListeners();
  }

  void stopPractice() {
    unawaited(_practice?.dispose());
    unawaited(_bot?.dispose());
    _practice = _bot = null;
  }

  Future<void> finishTutorial() async {
    if (!data.newcomer) return;
    data.newcomer = false;
    notifyListeners();
    await _vault!.save();
  }

  /// Null if it did not work.
  Future<Thread?> newGroup(List<String> ids) async {
    final t = await chats?.group(ids);
    unawaited(_syncPush());
    return t;
  }

  /// Null on success, otherwise what to tell the user.
  Future<String?> sendText(Thread t, String text) => _count(t, (c) => c.sendText(t, text));

  /// A photo or video counts as one message. Wipes [bytes].
  Future<String?> sendMedia(Thread t, MediaKind kind, Uint8List bytes) async {
    final e = bytes.length > maxMediaBytes(kind)
        ? 'That is too large. Try a shorter one.'
        : await _count(t, (c) => c.sendMedia(t, kind, bytes));
    bytes.fillRange(0, bytes.length, 0);
    return e;
  }

  Future<String?> _count(Thread t, Future<SendResult> Function(Threads c) send) async {
    final c = chatsOf(t.id), real = t.id != practiceId, now = DateTime.now();
    if (c == null) return 'Not sent. Try again in a moment.';
    if (real && data.quota.remaining(now) == 0) {
      return 'You have used all ${data.quota.limit} messages for today.${purchases.level == Purchases.mostPlus ? '' : ' instantchat Plus can raise that.'}';
    }
    final SendResult r;
    try {
      r = await send(c);
    } on FileSystemException {
      return 'Not sent. Your phone may be out of space.';
    }
    if (r == SendResult.tooLong) return 'That message is too long.';
    if (r == SendResult.nobody) return 'Everyone else has left.';
    if (r == SendResult.queueFull) {
      return 'Too much is still waiting to be delivered. Wait until some of it has arrived'
          '${purchases.plus ? '.' : ', or get instantchat Plus to have more waiting, for longer.'}';
    }
    if (real && _vault != null) {
      data.quota.take(now);
      await _vault!.save();
      notifyListeners();
    }
    return null;
  }

  Future<void> addContact(PairResult r, String avatar, {String name = ''}) async {
    final c = Contact(id: base64.encode(randomBytes(12)), avatar: avatar, name: tidyName(name));
    await chats!.add(c.id, r.secret, r.role);
    data.contacts.add(c);
    await _contactsChanged();
  }

  /// Kept on this phone only. Nothing, or only spaces, takes the name away.
  Future<void> setName(Contact c, String name) async {
    c.name = tidyName(name);
    await _contactsChanged();
  }

  static String? tidyName(String name) {
    // Without line breaks and characters that change the direction of text.
    final n = name.replaceAll(RegExp(r'[\u0000-\u001F\u007F-\u009F\u2028-\u202E\u2066-\u2069]'), ' ').replaceAll(RegExp(' +'), ' ').trim();
    return n.isEmpty ? null : n;
  }

  Future<void> setAvatar(Contact c, String avatar) async {
    c.avatar = avatar;
    await _contactsChanged();
  }

  /// People with whom nudity was allowed since unlocking. It starts the next
  /// time, so that nobody can be talked into it on the spot.
  final _tooSoon = <String>{};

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

  /// Null for a group, where it is never allowed.
  bool allowsNudity(Contact? p) =>
      p != null &&
      !isMinor &&
      p.nudity == true &&
      !(p.nudityFrom?.isAfter(DateTime.now()) ?? false) &&
      !_tooSoon.contains(p.id);

  /// The person to ask about, once ever. Until they choose otherwise, and if
  /// they just close the question, the answer is no.
  Contact? askAboutNudity(Contact? p) {
    if (p == null || p.nudity != null || isMinor) return null;
    unawaited(setNudity(p, false));
    return p;
  }

  Future<void> setNudity(Contact p, bool allow, {bool ownWord = false}) async {
    p.nudity = allow = allow && !isMinor;
    p.nudityFrom = allow && ownWord ? DateTime.now().add(ownWordWait) : null;
    if (allow) _tooSoon.add(p.id);
    await _vault!.save();
    notifyListeners();
  }

  Future<void> removeContact(Contact c) async {
    data.contacts.remove(c);
    final t = chats?[c.id];
    if (t != null) await chats!.remove(t);
    await _contactsChanged();
  }

  Future<void> _contactsChanged() async {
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
    await _connect();
    notifyListeners();
  }

  /// Closes the chats and forgets the keys. Used when leaving the app.
  void lock() {
    if (gate != Gate.open) return;
    _patrol?.cancel();
    _disconnect();
    if (TorService.supported) unawaited(_closing.then((_) => _tor.stop()));
    stopPractice();
    _tooSoon.clear();
    viewing = null;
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
    await _clearFiles();
    password = false;
    await _forgetTor();
    gate = Gate.setup;
    notifyListeners();
  }

  void _onScreen(Object? event) {
    if (event == 'screenshot') {
      final t = chats?[viewing ?? ''];
      if (t != null) unawaited(chats!.reportScreenshot(t));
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
