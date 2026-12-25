import 'dart:convert';
import 'dart:typed_data';

import 'util.dart';

/// Rotating user id. Like an authenticator code, it is derived from a shared
/// key and the clock, so only the two paired phones can compute it. The relay
/// sees unrelated random-looking ids that keep changing.
class MailboxSchedule {
  MailboxSchedule(this._key, this.period);
  final Uint8List _key;
  final Duration period;

  int epoch(DateTime t) =>
      t.millisecondsSinceEpoch ~/ period.inMilliseconds;

  Uint8List idFor(int epoch) => kdf(_key, 'mailbox', [u64(epoch)]);

  Uint8List current(DateTime t) => idFor(epoch(t));

  /// Neighbouring epochs too, to absorb clock skew between phones.
  List<Uint8List> listening(DateTime t) {
    final e = epoch(t);
    return [idFor(e - 1), idFor(e), idFor(e + 1)];
  }
}

String mailboxKey(Uint8List id) => base64.encode(id);
