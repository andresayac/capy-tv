// Away from the web: no worker, an isolate stretches the password. See argon2.dart.

/// The 32 bytes of Argon2id: null, for the caller to do it itself.
Future<List<int>?> argon2InWorker({
  required List<int> password,
  required List<int> salt,
  required int memoryKiB,
  required int passes,
}) async => null;
