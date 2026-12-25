import 'dart:convert';

import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';
import 'package:vibeinstantchat_crypto/vibeinstantchat_crypto.dart';
import 'package:test/test.dart';

const mem = 64; // Fast Argon2 settings for tests only.

Matcher fails(UnlockFailure r) =>
    throwsA(isA<UnlockException>().having((e) => e.reason, 'reason', r));

void main() {
  var up = 1000000; // Milliseconds since the phone started.
  Future<Vault> open(SecretStore s, String pin) =>
      Vault.unlock(s, pin, uptime: () => up, memoryKiB: mem);
  Contact contact() =>
      Contact(id: 'x', avatar: 'fox');

  test('reopens with the PIN only', () async {
    final s = MemoryStore();
    final v = await Vault.create(s, '123456', memoryKiB: mem);
    v.data.contacts.add(contact());
    await v.save();
    expect((await open(s, '123456')).data.contacts.single.avatar, 'fox');
    await expectLater(open(s, '000000'), fails(UnlockFailure.wrongPin));
  });

  test('a choice about nudity is kept, and unasked stays unasked', () {
    for (final choice in [null, false, true]) {
      final c = Contact(id: 'x', avatar: 'fox', nudity: choice);
      final j = jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>;
      expect(j.containsKey('nudity'), choice != null);
      expect(Contact.fromJson(j).nudity, choice);
    }
  });

  test('duress PIN wipes and looks normal', () async {
    final s = MemoryStore();
    final v = await Vault.create(s, '123456', memoryKiB: mem);
    v.data.contacts.add(contact());
    v.data.chatKey = randomBytes(32);
    await v.save();
    expect((await open(s, '123456')).data.chatKey, v.data.chatKey);
    expect(await v.setDuressPin('123456'), isFalse);
    expect(await v.setDuressPin('999999'), isTrue);
    final old = Map.of(s.data);
    final d = await open(s, '999999');
    expect(d.data.contacts, isEmpty);
    expect(d.data.chatKey, isNull, reason: 'nothing can open the chats');
    expect(s.data['v'], isNot(old['v']));
    expect(s.data['v']!.length, old['v']!.length);
    expect((await open(s, '999999')).data.contacts, isEmpty);
    await expectLater(open(s, '123456'), fails(UnlockFailure.wrongPin));
  });

  test('stored size does not show whether a duress PIN is set', () async {
    final s = MemoryStore();
    final v = await Vault.create(s, '123456', memoryKiB: mem);
    final before = s.data['v']!.length;
    await v.setDuressPin('999999');
    expect(s.data['v']!.length, before);
  });

  test('guessing is slowed down, then erases everything', () async {
    final s = MemoryStore();
    await Vault.create(s, '123456', memoryKiB: mem);
    for (var i = 0; i < 4; i++) {
      await expectLater(open(s, '00000$i'), fails(UnlockFailure.wrongPin));
    }
    await expectLater(open(s, '123456'), fails(UnlockFailure.throttled));
    for (var i = 0; i < 5; i++) {
      up += 3600000;
      await expectLater(open(s, '00000$i'), fails(UnlockFailure.wrongPin));
    }
    up += 3600000;
    await expectLater(open(s, '000009'), fails(UnlockFailure.wiped));
    expect(s.data, isEmpty);
  });

  test('restarting the phone restarts the wait, never skips it', () async {
    final s = MemoryStore();
    up = 5000000;
    await Vault.create(s, '123456', memoryKiB: mem);
    for (var i = 0; i < 4; i++) {
      await expectLater(open(s, '00000$i'), fails(UnlockFailure.wrongPin));
    }
    up = 1000;
    await expectLater(open(s, '123456'), fails(UnlockFailure.throttled));
    up += 29000;
    await expectLater(open(s, '123456'), fails(UnlockFailure.throttled));
    up += 2000;
    await open(s, '123456');
    up = 1000000;
  });

  test('a wait left by an older version does not lock anyone out', () async {
    final s = MemoryStore();
    await Vault.create(s, '123456', memoryKiB: mem);
    s.data['t'] = '4:${DateTime.utc(2027).millisecondsSinceEpoch}';
    await expectLater(open(s, '123456'), fails(UnlockFailure.throttled));
    up += 31000;
    await open(s, '123456');
  });

  test('changing to a password keeps the data and clears duress', () async {
    final s = MemoryStore();
    final v = await Vault.create(s, '123456', memoryKiB: mem);
    v.data.contacts.add(contact());
    await v.setDuressPin('999999');
    expect(await v.matches('999999'), isFalse);
    expect(await v.matches('123456'), isTrue);
    await expectLater(v.change('short', password: true), throwsArgumentError);
    await v.change('correct horse', password: true);
    expect(await Vault.asksPassword(s), isTrue);
    await expectLater(open(s, '123456'), fails(UnlockFailure.wrongPin));
    await expectLater(open(s, '999999'), fails(UnlockFailure.wrongPin));
    final again = await open(s, 'correct horse');
    expect(again.data.contacts, hasLength(1));
    await again.setDuressPin('battery staple');
    expect((await open(s, 'battery staple')).password, isTrue);
    expect(await Vault.asksPassword(s), isTrue);
  });

  test('uptime moves forward', () async {
    final a = uptimeMs();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(uptimeMs() - a, inInclusiveRange(15, 5000));
    expect(a, greaterThan(0));
  });
}
