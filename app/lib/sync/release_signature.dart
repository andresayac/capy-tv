// The signature of a release's file, made with the owner's key (tool/release_key.dart) and checked
// by the app before it installs an update (app_update.dart). No Flutter here: the tool uses it too.
import 'dart:convert';

import 'package:cryptography/cryptography.dart';

/// What is signed: the build too, so that an old installer is not offered as a newer one.
List<int> _signed(int build, String name, String sha256) =>
    utf8.encode('Capy TV release\n$build\n$name\n${sha256.toLowerCase()}');

/// The public key, in base64, of the private one [key] (32 bytes in base64).
Future<String> publicKeyOf(String key) async => base64.encode((await (await _pair(key)).extractPublicKey()).bytes);

Future<SimpleKeyPair> _pair(String key) => Ed25519().newKeyPairFromSeed(base64.decode(key.trim()));

/// Signs the file [name] of [build], whose digest is [sha256] (hex), with the private [key].
Future<String> signRelease(String key, {required int build, required String name, required String sha256}) async {
  final signature = await Ed25519().sign(_signed(build, name, sha256), keyPair: await _pair(key));
  return base64.encode(signature.bytes);
}

/// Whether [signature] is that of the file, made with the private key of [publicKey]. A key or a
/// signature that cannot be read is a no.
Future<bool> isReleaseSigned(
  String publicKey,
  String signature, {
  required int build,
  required String name,
  required String sha256,
}) async {
  try {
    return await Ed25519().verify(
      _signed(build, name, sha256),
      signature: Signature(
        base64.decode(signature),
        publicKey: SimplePublicKey(base64.decode(publicKey.trim()), type: KeyPairType.ed25519),
      ),
    );
  } on Object {
    return false;
  }
}
