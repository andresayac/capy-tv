// What the browser says about the device the app runs on (see device.dart). Away from the web there
// is no browser and both answers are no. The implementation is picked when the app is compiled, as
// in platform.dart.
export 'browser_native.dart' if (dart.library.js_interop) 'browser_web.dart';
