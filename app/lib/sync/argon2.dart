// The sync password's stretching (Argon2id) away from the page in a browser, where there are no
// isolates and seconds of it would freeze the page: in a worker (tool/argon2_worker.dart). Away
// from the web there is none here: an isolate does it (see SignInKeys.password). The
// implementation is picked when the app is compiled, as in platform.dart.
export 'argon2_native.dart' if (dart.library.js_interop) 'argon2_web.dart';
