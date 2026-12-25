import 'dart:io';

import 'package:flutter/services.dart';

enum Age {
  adult,

  /// Apple says this person is under 18.
  minor,

  /// The person or a parent did not share it, or it could not be asked.
  unknown,

  /// This phone has no way to tell: Android, and iPhones before iOS 26.
  unsupported,
}

/// Whether this phone can ask Apple at all.
Future<bool> canAskAge() async {
  if (!Platform.isIOS) return false;
  try {
    return await const MethodChannel('vibeinstantchat/age').invokeMethod<bool>('can') ?? false;
  } on Exception {
    return false;
  }
}

/// Asks Apple whether the person is 18 or over. May show Apple's own question.
Future<Age> askAge() async {
  if (!Platform.isIOS) return Age.unsupported;
  try {
    final said = await const MethodChannel('vibeinstantchat/age').invokeMethod<String>('ask');
    return Age.values.asNameMap()[said] ?? Age.unknown;
  } on Exception {
    return Age.unknown;
  }
}
