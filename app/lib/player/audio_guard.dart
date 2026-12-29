// The player's sound on Android while the app is on screen and background play is off (with it on,
// BackgroundPlay's service does the same): the audio focus, so a call or another app's sound
// pauses the player rather than playing over it, and headphones coming out pause it rather than
// going on through the speaker. See AudioGuard.kt.
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import '../platform.dart';

abstract final class AudioGuard {
  static const _channel = MethodChannel('iptv_player/audio');

  /// The player holding the sound, told "pause" (for a while: a call), "play" (back from that)
  /// or "lost" (for good: another app, headphones out).
  static void Function(String change)? _holder;

  /// What Android would say, to the player holding the sound; false when none does.
  @visibleForTesting
  static bool say(String change) {
    _holder?.call(change);
    return _holder != null;
  }

  /// Takes the sound for [onChange]'s player; again after it was lost, as it plays once more.
  static Future<void> hold(void Function(String change) onChange) async {
    _holder = onChange;
    if (!isAndroid) return;
    _channel.setMethodCallHandler((call) async => _holder?.call(call.method));
    try {
      await _channel.invokeMethod<void>('hold', true);
    } on Object {
      // No guard: the sound goes on as before
    }
  }

  /// Lets go of the sound, if [onChange]'s player still holds it.
  static Future<void> release(void Function(String change) onChange) async {
    if (_holder != onChange) return; // a method torn off again is equal, not identical
    _holder = null;
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<void>('hold', false);
    } on Object {
      // Gone with the app
    }
  }
}
