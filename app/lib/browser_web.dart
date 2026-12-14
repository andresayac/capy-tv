// What the browser says about the device. See browser.dart.
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

@JS('matchMedia')
external JSObject _matchMedia(JSString query);

@JS('navigator')
external JSObject get _navigator;

bool _matches(String query) {
  try {
    return _matchMedia(query.toJS).getProperty<JSAny?>('matches'.toJS).dartify() == true;
  } on Object {
    return false;
  }
}

/// Whether the browser is on a touch screen, a phone's or a tablet's: its main pointer is a finger.
/// A computer with a touch screen still has a mouse or a touchpad as its main one.
bool get browserOnTouchScreen => _matches('(pointer: coarse)');

/// Whether the page was opened as an installed app: from the Home Screen icon on an iPhone or an
/// iPad (navigator.standalone), or installed from Chrome or Edge.
bool get browserInstalledApp =>
    _navigator.getProperty<JSAny?>('standalone'.toJS).dartify() == true ||
    _matches('(display-mode: standalone)') ||
    _matches('(display-mode: fullscreen)');
