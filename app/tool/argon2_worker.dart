// The browser's worker that stretches the sync password, off the page's thread: Argon2id is seconds
// of work in JavaScript (about 5 s on a desktop, more on a phone), during which the page could not
// draw nor take a tap. tool/build_web.ps1 compiles it to argon2_worker.js beside the app; the app
// (see lib/sync/argon2_web.dart) sends it the password, the salt and the cost, and gets the 32
// bytes back. The same algorithm and settings as the app's own: the same keys on every device.
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

@JS('self')
external JSObject get _self;

void main() {
  _self['onmessage'] = ((JSObject event) {
    _stretch(event.getProperty<JSObject>('data'.toJS));
  }).toJS;
}

Future<void> _stretch(JSObject job) async {
  try {
    final password = job.getProperty<JSUint8Array>('password'.toJS).toDart;
    final salt = job.getProperty<JSUint8Array>('salt'.toJS).toDart;
    final memory = job.getProperty<JSNumber>('memoryKiB'.toJS).toDartInt;
    final passes = job.getProperty<JSNumber>('passes'.toJS).toDartInt;
    final key = await DartArgon2id(
      memory: memory,
      parallelism: 1,
      iterations: passes,
      hashLength: 32,
    ).deriveKey(secretKey: SecretKey(password), nonce: salt);
    final bytes = Uint8List.fromList(await key.extractBytes());
    _reply('key', bytes.toJS);
  } on Object catch (e) {
    _reply('error', '${e.runtimeType}'.toJS);
  }
}

void _reply(String name, JSAny value) {
  final reply = JSObject()..setProperty(name.toJS, value);
  _self.callMethod('postMessage'.toJS, reply);
}
