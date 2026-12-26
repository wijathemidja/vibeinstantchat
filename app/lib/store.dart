import 'package:flutter/services.dart';

/// One-off purchases, checked against Apple's or Google's signature on this
/// phone. On iPhones, what was bought in minute, instantchat or minutex counts
/// in all three. There is no instantchat server involved.
class Purchases {
  Purchases() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') await refresh();
    });
  }

  static const _channel = MethodChannel('vibeinstantchat/store');
  static const plusId = 'com.wijathemidja.vibeinstantchat.plus';
  static const looksId = 'com.wijathemidja.vibeinstantchat.looks';

  void Function()? onChange;
  Set<String> _owned = {};

  /// Local prices by product id, empty until the shop answers.
  Map<String, String> prices = {};

  /// A hundred more messages a day, forever.
  bool get plus => _owned.contains(plusId);

  /// More icons and colours.
  bool get looks => _owned.contains(looksId);

  Future<void> refresh() => _read('owned');

  Future<bool> _read(String method) async {
    try {
      _owned = {...?await _channel.invokeListMethod<String>(method)};
      onChange?.call();
      return true;
    } on PlatformException {
      return false; // Keep what is known: the shop may just be unreachable.
    } on MissingPluginException {
      return false; // Tests.
    }
  }

  Future<void> loadPrices() async {
    try {
      prices = await _channel.invokeMapMethod<String, String>('products', [plusId, looksId]) ?? {};
      onChange?.call();
    } on PlatformException {
      // The buttons stay off.
    } on MissingPluginException {
      // Tests.
    }
  }

  /// What to tell the person, or null.
  Future<String?> buy(String id) async {
    try {
      final r = await _channel.invokeMethod<String>('buy', id);
      await refresh();
      return r == 'pending' ? 'Waiting for approval.' : null;
    } on PlatformException catch (e) {
      return e.code == 'cancelled' ? null : 'That did not work. You have not been charged.';
    }
  }

  Future<String?> restore() async =>
      !await _read('restore') ? 'Could not reach the shop.' : (_owned.isEmpty ? 'No purchases found. If you bought it in another of our apps, restore it there first.' : 'Restored.');
}
