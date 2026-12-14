// The browser's full screen. See browser_fullscreen.dart.
//
// The page itself (<html>) goes full screen, as media_kit did: the player's controls are Flutter's
// and must come along. iPadOS before 16.4 has only the webkit-prefixed names.
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';

@JS('document')
external JSObject get _document;

JSObject get _root => _document.getProperty<JSObject>('documentElement'.toJS);

bool _flag(String name) => _document.getProperty<JSAny?>(name.toJS).dartify() == true;

/// Whether the browser can put the page in full screen: false in Safari on an iPhone, and in a
/// frame that is not allowed to.
bool get browserHasFullScreen => _flag('fullscreenEnabled') || _flag('webkitFullscreenEnabled');

/// Whether the page is in full screen now.
bool get _inFullScreen =>
    !_document.getProperty<JSAny?>('fullscreenElement'.toJS).isUndefinedOrNull ||
    !_document.getProperty<JSAny?>('webkitFullscreenElement'.toJS).isUndefinedOrNull;

/// Puts the page in full screen or takes it out. A browser that refuses (no tap just before)
/// leaves it as it was, and [watchBrowserFullScreen] says nothing.
Future<void> setBrowserFullScreen(bool on) async {
  if (on == _inFullScreen) return;
  try {
    final JSAny? result;
    if (on) {
      final root = _root;
      result = root.callMethod<JSAny?>(
        (root.has('requestFullscreen') ? 'requestFullscreen' : 'webkitRequestFullscreen').toJS,
      );
    } else {
      result = _document.callMethod<JSAny?>(
        (_document.has('exitFullscreen') ? 'exitFullscreen' : 'webkitExitFullscreen').toJS,
      );
    }
    // The prefixed ones answer nothing; the others a promise, rejected when refused
    if (result.isA<JSPromise<JSAny?>>()) await (result as JSPromise<JSAny?>).toDart;
  } on Object catch (e) {
    debugPrint('fullscreen: the browser refused (${e.runtimeType})');
  }
}

/// Calls [changed] each time the page goes in or out of full screen, by the app or not (Esc, the
/// browser's own button or gesture).
void watchBrowserFullScreen(void Function(bool on) changed) {
  final listener = ((JSAny _) => changed(_inFullScreen)).toJS;
  for (final type in const ['fullscreenchange', 'webkitfullscreenchange']) {
    _document.callMethod('addEventListener'.toJS, type.toJS, listener);
  }
}

/// Marks the page (`<html data-capy-fullscreen>`) while the app makes its own full screen, so what
/// index.html draws over the app (the installation tip) keeps out of the picture.
void markOwnFullScreen(bool on) {
  try {
    on
        ? _root.callMethod('setAttribute'.toJS, 'data-capy-fullscreen'.toJS, ''.toJS)
        : _root.callMethod('removeAttribute'.toJS, 'data-capy-fullscreen'.toJS);
  } on Object {
    // Not our page (a test): nothing to mark
  }
}
