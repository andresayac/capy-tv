// The key that signs the Windows installer of each release, so that the apps built with its public
// half take no other from the sync server (docs/development.md, "Signed updates").
//
//   dart tool/release_key.dart new <file>        makes a key in <file>, which must be outside any
//                                                repository, and prints its UPDATE_PUBLIC_KEY
//   dart tool/release_key.dart sign <app.json>   signs the installer app.json names, which is beside
//                                                it, with the key in the environment's RELEASE_KEY;
//                                                with UPDATE_PUBLIC_KEY there too, stops when it is
//                                                not that key's: the apps would refuse the update
//
// Never by argument: it would stay in the shell's history. Run it after flutter pub get.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:iptv_player/sync/release_signature.dart';

Future<void> main(List<String> args) async {
  try {
    switch (args) {
      case ['new', final path]:
        final public = await newReleaseKey(File(path));
        stdout.writeln('The private key is in $path: keep it, with a copy, out of reach of others.');
        stdout.writeln('UPDATE_PUBLIC_KEY=$public');
      case ['sign', final path]:
        final env = Platform.environment;
        final public = env['UPDATE_PUBLIC_KEY'] ?? '';
        await signManifest(File(path), env['RELEASE_KEY'] ?? '', publicKey: public);
        stdout.writeln('Signed: $path');
        if (public.trim().isEmpty) {
          stderr.writeln('WARNING: no UPDATE_PUBLIC_KEY, so an app built like this takes any update, signed or not');
        }
      default:
        throw const FormatException('Usage: release_key.dart new <file> | sign <app.json>');
    }
  } on FormatException catch (e) {
    // Its message alone: the rest of it may be the key
    stderr.writeln(e.message);
    exitCode = 1;
  } on FileSystemException catch (e) {
    stderr.writeln('$e');
    exitCode = 1;
  }
}

/// Makes a private key in [file] and gives its public one.
Future<String> newReleaseKey(File file) async {
  // As a URI, a path has no ".." left: "../../release.key" does not go through the clone it leaves
  for (var dir = File.fromUri(file.absolute.uri).parent; ; dir = dir.parent) {
    // A folder in a clone, a file in a worktree
    if (FileSystemEntity.typeSync('${dir.path}/.git') != FileSystemEntityType.notFound) {
      throw FormatException('${dir.path} is a repository: keep the key outside');
    }
    if (dir.path == dir.parent.path) break;
  }
  // Never over another one: the apps built with that one's public key would take no more updates
  file.createSync(exclusive: true);
  // Only for its owner, before there is anything in it
  if (!Platform.isWindows) await Process.run('chmod', ['600', file.path]);
  final pair = await Ed25519().newKeyPair();
  final key = base64.encode(await pair.extractPrivateKeyBytes());
  file.writeAsStringSync('$key\n');
  return publicKeyOf(key);
}

/// Signs with [key] the Windows installer that [manifest] names, and says so in it.
Future<void> signManifest(File manifest, String key, {String publicKey = ''}) async {
  final String public;
  try {
    public = await publicKeyOf(key);
  } on Object {
    throw const FormatException('RELEASE_KEY has no key made with release_key.dart new');
  }
  if (publicKey.trim().isNotEmpty && publicKey.trim() != public) {
    throw const FormatException('UPDATE_PUBLIC_KEY is not that of RELEASE_KEY: the apps would refuse this update');
  }
  final release = jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>;
  final name = (release['files'] as Map)['windows-x64'];
  if (name is! String) throw FormatException('${manifest.path} names no Windows installer');
  final digest = await Sha256().hash(File('${manifest.absolute.parent.path}/$name').readAsBytesSync());
  final sha256 = [for (final b in digest.bytes) b.toRadixString(16).padLeft(2, '0')].join();
  // Apart from the files, whose names servers from before read as they are
  release['signatures'] = {
    'windows-x64': await signRelease(key, build: release['build'] as int, name: name, sha256: sha256),
  };
  manifest.writeAsStringSync('${jsonEncode(release)}\n');
}
