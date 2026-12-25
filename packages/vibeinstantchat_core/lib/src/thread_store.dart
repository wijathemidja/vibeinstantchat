import 'dart:io';
import 'dart:typed_data';

import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';

import 'transport.dart';
import 'util.dart';
import 'vault.dart' show padLarge, unpadLarge;

/// Where chats are kept.
abstract interface class ThreadStore {
  Future<List<Uint8List>> load();
  Future<void> save(String id, Uint8List chat);
  Future<void> delete(String id);

  /// Photos and videos are kept as the frames they travelled in, encrypted
  /// with their own key, which is saved in the chat.
  Future<void> writeFrames(String media, Map<int, Uint8List> frames);
  Future<Uint8List?> readFrames(String media);
  Future<void> deleteMedia(String media);
  Future<Set<String>> listMedia();
  Future<void> close();
}

/// Loses everything when closed. For tests and the practice chat.
class MemoryThreadStore implements ThreadStore {
  final chats = <String, Uint8List>{};
  final media = <String, Uint8List>{};

  @override
  Future<List<Uint8List>> load() async =>
      [for (final c in chats.values) Uint8List.fromList(c)];
  @override
  Future<void> save(String id, Uint8List chat) async => chats[id] = chat;
  @override
  Future<void> delete(String id) async => chats.remove(id);
  @override
  Future<void> writeFrames(String name, Map<int, Uint8List> frames) async {
    for (final MapEntry(key: i, value: f) in frames.entries) {
      var all = media[name] ?? Uint8List(0);
      final end = (i + 1) * frameBytes;
      if (all.length < end) all = Uint8List(end)..setAll(0, all);
      media[name] = all..setAll(i * frameBytes, f);
    }
  }

  @override
  Future<Uint8List?> readFrames(String name) async =>
      media[name] == null ? null : Uint8List.fromList(media[name]!);
  @override
  Future<void> deleteMedia(String name) async => media.remove(name);
  @override
  Future<Set<String>> listMedia() async => media.keys.toSet();
  @override
  Future<void> close() async {}
}

/// Files that only the key in the vault can open. Their names say nothing.
class FileThreadStore implements ThreadStore {
  /// Copies [key], so that locking the vault cannot make a chat look damaged.
  FileThreadStore(this._folder, Uint8List key) : _key = Uint8List.fromList(key);
  final Directory _folder;
  final Uint8List _key;

  /// One thing at a time, so that an older save never overwrites a newer one.
  Future<void> _last = Future.value();
  Future<T> _do<T>(Future<T> Function() f) {
    final r = _last.then((_) => f());
    _last = r.then((_) {}, onError: (_) {});
    return r;
  }

  /// Finishes what was asked for, then forgets the key.
  @override
  Future<void> close() => _do(() async => wipe(_key));

  static Future<void> clear(Directory folder) async {
    if (folder.existsSync()) await folder.delete(recursive: true);
  }

  File _chat(String id) => File(
      '${_folder.path}/c${_hex(kdf(_key, 'chat-file', [blake2b(utf8Bytes(id))]))}');
  File _media(String name) => File('${_folder.path}/m$name');
  static String _hex(Uint8List b) =>
      b.take(16).map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  static String _name(FileSystemEntity f) => f.uri.pathSegments.last;

  @override
  Future<List<Uint8List>> load() => _do(() async {
        await _folder.create(recursive: true);
        final out = <Uint8List>[];
        for (final f in _folder.listSync().whereType<File>()) {
          final name = _name(f);
          if (name.endsWith('.new')) {
            await f.delete(); // The app was stopped while writing.
          } else if (name.startsWith('c')) {
            try {
              out.add(unpadLarge(
                  openBox(_key, await f.readAsBytes(), utf8Bytes(name))));
            } on CryptoException {
              await f.delete(); // Nobody can ever read it.
            }
          }
        }
        return out;
      });

  @override
  Future<void> save(String id, Uint8List chat) {
    final f = _chat(id);
    final box = sealBox(_key, padLarge(chat), utf8Bytes(_name(f)));
    return _do(() async {
      // Moved over the old one, so a crash leaves a whole file.
      final next = File('${f.path}.new');
      await next.writeAsBytes(box, flush: true);
      await next.rename(f.path);
    });
  }

  @override
  Future<void> delete(String id) {
    final f = _chat(id);
    return _do(() async {
      if (f.existsSync()) await f.delete();
    });
  }

  @override
  Future<void> writeFrames(String media, Map<int, Uint8List> frames) =>
      _do(() async {
        final f = await _media(media).open(mode: FileMode.append);
        try {
          for (final MapEntry(key: i, value: b) in frames.entries) {
            await f.setPosition(i * frameBytes);
            await f.writeFrom(b);
          }
          await f.flush();
        } finally {
          await f.close();
        }
      });

  @override
  Future<Uint8List?> readFrames(String media) => _do(() async {
        final f = _media(media);
        return f.existsSync() ? await f.readAsBytes() : null;
      });

  @override
  Future<void> deleteMedia(String media) => _do(() async {
        final f = _media(media);
        if (f.existsSync()) await f.delete();
      });

  @override
  Future<Set<String>> listMedia() => _do(() async => {
        for (final f in _folder.listSync().whereType<File>())
          if (_name(f).startsWith('m')) _name(f).substring(1)
      });
}
