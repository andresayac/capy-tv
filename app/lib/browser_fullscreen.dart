// The browser's full screen, for the player's (see DesktopWindow.setFullScreen).
//
// Safari on an iPhone has none for a page: only a <video> goes full screen there, and the app draws
// its picture in a canvas (movi) as often as in a <video>. The player then makes a full screen of
// its own (see Sideways). The implementation is picked when the app is compiled, as in platform.dart.
export 'browser_fullscreen_native.dart' if (dart.library.js_interop) 'browser_fullscreen_web.dart';
