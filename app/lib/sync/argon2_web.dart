// The sync password stretched in a worker, off the page's thread. See argon2.dart.
//
// index.html names the worker (window.capyArgon2Worker), which tool/build_web.ps1 compiles from
// tool/argon2_worker.dart. A build without it (flutter run) answers null and the page does the
// work itself, as before.
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';

@JS('Worker')
extension type _Worker._(JSObject _) implements JSObject {
  external factory _Worker(JSString url);
  external void postMessage(JSAny? message);
  external void terminate();
}

/// The 32 bytes of Argon2id with [memoryKiB] and [passes] (one lane), or null where the worker
/// cannot be had: for the caller to do it itself.
Future<List<int>?> argon2InWorker({
  required List<int> password,
  required List<int> salt,
  required int memoryKiB,
  required int passes,
}) async {
  final url = globalContext.getProperty<JSAny?>('capyArgon2Worker'.toJS);
  if (url == null || !url.isA<JSString>()) return null;
  final _Worker worker;
  try {
    worker = _Worker(url as JSString);
  } on Object {
    return null; // not allowed here
  }
  final done = Completer<List<int>?>();
  worker['onmessage'] = ((JSObject event) {
    final key = event.getProperty<JSObject>('data'.toJS).getProperty<JSAny?>('key'.toJS);
    if (!done.isCompleted) done.complete(key != null && key.isA<JSUint8Array>() ? (key as JSUint8Array).toDart : null);
  }).toJS;
  // Missing (a build without it) or failed to start: the page does it
  worker['onerror'] = ((JSObject event) {
    event.callMethod('preventDefault'.toJS);
    if (!done.isCompleted) done.complete(null);
  }).toJS;
  worker.postMessage(
    JSObject()
      ..setProperty('password'.toJS, Uint8List.fromList(password).toJS)
      ..setProperty('salt'.toJS, Uint8List.fromList(salt).toJS)
      ..setProperty('memoryKiB'.toJS, memoryKiB.toJS)
      ..setProperty('passes'.toJS, passes.toJS),
  );
  try {
    final key = await done.future;
    if (key == null) debugPrint('sync: the password worker is not available; stretching on the page');
    return key;
  } finally {
    worker.terminate();
  }
}
