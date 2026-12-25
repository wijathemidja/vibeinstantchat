import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:tor/tor.dart';

/// Runs Tor inside the app while Ultra Secure is on.
class TorService {
  static bool get supported => Platform.isIOS || Platform.isAndroid;

  /// The cache folder is never part of a phone backup. It holds Tor's public
  /// directory and chosen entry points, nothing about people or messages.
  Future<Directory> _folder() async =>
      Directory('${(await getApplicationCacheDirectory()).path}/tor');

  /// Starts Tor if needed. Gives the port of its proxy inside this phone.
  Future<int> port() async {
    final tor = await Tor.init();
    if (tor.port < 0) {
      final dir = await _folder();
      await dir.create(recursive: true);
      await tor.start(dataDirPath: dir.path);
    }
    if (tor.port < 0) throw const SocketException('Tor is not ready');
    return tor.port;
  }

  Future<void> stop() async {
    if (Tor.instance.started || Tor.instance.starting) await Tor.instance.stop();
  }

  /// Leaves no sign that Tor was ever used here.
  Future<void> forget() async {
    await stop();
    final dir = await _folder();
    if (dir.existsSync()) await dir.delete(recursive: true);
  }
}
