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

  /// Plus comes in hundreds of messages a day. Each product adds the hundreds
  /// after the first number, up to the second, so that somebody who has some
  /// already pays only for the rest. The shops have no other way to do that.
  static const plusProducts = {
    plusId: (0, 1),
    '${plusId}200': (0, 2),
    '${plusId}300': (0, 3),
    '${plusId}100to200': (1, 2),
    '${plusId}100to300': (1, 3),
    '${plusId}200to300': (2, 3),
  };
  static const mostPlus = 3;

  void Function()? onChange;
  Set<String> _owned = {};

  /// Local prices by product id, empty until the shop answers.
  Map<String, String> prices = {};

  /// The hundreds that were bought. After a refund there can be a gap.
  Set<int> get _hundreds => {
        for (final e in plusProducts.entries)
          if (_owned.contains(e.key))
            for (var i = e.value.$1; i < e.value.$2; i++) i,
      };

  /// How many hundred more messages a day, forever.
  int get level => _hundreds.length;
  bool get plus => level > 0;

  /// The product that leads from what is owned to [target] hundreds, or null.
  String? wayTo(int target) {
    final have = _hundreds;
    return plusProducts.entries
        .where((e) =>
            e.value.$2 - e.value.$1 == target - have.length &&
            !have.any((i) => i >= e.value.$1 && i < e.value.$2))
        .firstOrNull
        ?.key;
  }

  /// What [target] hundreds cost somebody who has none.
  String? fullPrice(int target) =>
      prices[plusProducts.entries.firstWhere((e) => e.value == (0, target)).key];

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
      prices = await _channel.invokeMapMethod<String, String>('products', [...plusProducts.keys, looksId]) ?? {};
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
