// Signed updates: the key and signature tool/release_key.dart makes, and what a build with the
// public key takes from the sync server. The keys here are made for each test.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iptv_player/sync/app_update.dart';
import 'package:iptv_player/sync/sync_client.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../tool/release_key.dart';

void main() {
  late Directory dir;
  late File key, manifest, installer;
  late String public;

  /// The release in the folder as build_windows.sh leaves it, signed with [with_] when given.
  Future<void> release({int build = 42, File? with_}) async {
    manifest.writeAsStringSync(
      '{"version": "1.2", "build": $build, "files": '
      '{"windows-x64": "CapyTV-Setup.exe", "arm64-v8a": "CapyTV-64bit.apk"}}\n',
    );
    if (with_ != null) await signManifest(manifest, with_.readAsStringSync(), publicKey: public);
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('signed');
    key = File('${dir.path}/release.key');
    public = await newReleaseKey(key);
    manifest = File('${dir.path}/app.json');
    installer = File('${dir.path}/CapyTV-Setup.exe')..writeAsStringSync('the installer');
    await release();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('the key', () {
    test('is never made in a repository, nor over another', () async {
      Directory('${dir.path}/clone/.git').createSync(recursive: true);
      final inside = File('${dir.path}/clone/app/release.key');
      await expectLater(newReleaseKey(inside), throwsFormatException);
      expect(inside.existsSync(), isFalse);
      // Written from inside the clone, but out of it
      final beside = File('${dir.path}/clone/app/../../beside.key');
      Directory('${dir.path}/clone/app').createSync();
      await newReleaseKey(beside);
      expect(File('${dir.path}/beside.key').existsSync(), isTrue);
      final before = key.readAsStringSync();
      await expectLater(newReleaseKey(key), throwsA(isA<FileSystemException>()));
      expect(key.readAsStringSync(), before);
    });

    test('that is not the one the apps were built with signs nothing', () async {
      final other = File('${dir.path}/other.key');
      await newReleaseKey(other);
      final before = manifest.readAsStringSync();
      await expectLater(release(with_: other), throwsFormatException);
      await expectLater(signManifest(manifest, ''), throwsFormatException);
      expect(manifest.readAsStringSync(), before);
    });
  });

  test('the manifest keeps what servers and scripts from before read', () async {
    await release(with_: key);
    final j = jsonDecode(manifest.readAsStringSync()) as Map;
    expect((j['version'], j['build']), ('1.2', 42));
    expect(j['files'], {'windows-x64': 'CapyTV-Setup.exe', 'arm64-v8a': 'CapyTV-64bit.apk'});
    expect((j['signatures'] as Map).keys, ['windows-x64']);
  });

  group('a build with the public key', () {
    final place = AppUpdate.place;
    late Directory updates;
    var downloads = 0;

    // A server that answers with what is in the folder, as server/internal/syncserver/release.go
    // does; one from before the signatures leaves them out
    SyncClient serving({bool old = false}) => SyncClient(
      Uri.parse('https://sync.example/'),
      token: 't',
      client: MockClient((req) async {
        final j = jsonDecode(manifest.readAsStringSync()) as Map;
        if (req.url.path != '/v1/app') {
          downloads++;
          return http.Response.bytes(installer.readAsBytesSync(), 200);
        }
        final signature = old ? null : (j['signatures'] as Map?)?['windows-x64'];
        return http.Response(
          jsonEncode({
            'version': j['version'],
            'build': j['build'],
            'files': {
              'windows-x64': {
                'name': (j['files'] as Map)['windows-x64'],
                'size': installer.lengthSync(),
                'sha256': await AppUpdate.sha256Of(installer),
                'signature': ?signature,
              },
            },
          }),
          200,
        );
      }),
    );

    Future<File> update({bool old = false}) => AppUpdate.download(
      serving(old: old),
      const AppRelease(version: '1.2', build: 42, abi: 'windows-x64', name: 'CapyTV-Setup.exe', size: 1, sha256: ''),
    );

    Future<void> refused({bool old = false}) async {
      downloads = 0;
      await expectLater(update(old: old), throwsA(isA<UpdateDamaged>()));
      expect(downloads, 0, reason: 'not even downloaded');
    }

    setUp(() {
      updates = Directory('${dir.path}/updates');
      AppUpdate.place = () async => updates;
      AppUpdate.publicKey = public;
    });
    tearDown(() {
      AppUpdate.place = place;
      AppUpdate.publicKey = '';
      AppUpdate.reset();
    });

    test('takes the installer its owner signed', () async {
      await release(with_: key);
      expect((await update()).readAsStringSync(), 'the installer');
    });

    test('takes no other: unsigned, changed, of another number, name or key', () async {
      await refused();
      await release(with_: key);
      await refused(old: true);

      installer.writeAsStringSync('another program');
      await refused();
      installer.writeAsStringSync('the installer');

      final signed = manifest.readAsStringSync();
      manifest.writeAsStringSync(signed.replaceFirst('"build":42', '"build":43'));
      await refused();
      manifest.writeAsStringSync(signed.replaceFirst('CapyTV-Setup.exe', 'Other.exe'));
      await refused();
      manifest.writeAsStringSync(signed.replaceFirst(RegExp('"windows-x64":"[^"]*=="'), '"windows-x64":"nonsense"'));
      await refused();

      final other = File('${dir.path}/other.key');
      await newReleaseKey(other);
      await release();
      await signManifest(manifest, other.readAsStringSync());
      await refused();

      AppUpdate.publicKey = 'not a key';
      await release(with_: key);
      await refused();
    });

    test('one without it takes it signed or not, as before', () async {
      AppUpdate.publicKey = '';
      expect((await update()).readAsStringSync(), 'the installer');
      updates.deleteSync(recursive: true);
      await release(with_: key);
      expect((await update()).readAsStringSync(), 'the installer');
    });

    test('is not offered what it would refuse, and says why', () async {
      PackageInfo.setMockInitialValues(
        appName: 'Capy TV',
        packageName: 'capy',
        version: '0.1.0',
        buildNumber: '1',
        buildSignature: '',
      );
      await AppUpdate.check(serving(), now: true);
      expect((AppUpdate.available.value, AppUpdate.unsigned), (null, true));
      await release(with_: key);
      await AppUpdate.check(serving(), now: true);
      expect((AppUpdate.available.value?.build, AppUpdate.unsigned), (42, false));
    }, skip: Platform.isWindows ? false : 'this app updates itself on Windows and Android only');
  });
}
