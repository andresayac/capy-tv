// A recording's file is named after its title: a guide that puts the synopsis there, or sends a
// control character, still gives a name the device accepts.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/data/profiles.dart';
import 'package:iptv_player/data/recordings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory dir;
  setUp(() => Recordings.folderForTests = dir = Directory.systemTemp.createTempSync('recordings'));
  tearDown(() {
    Recordings.folderForTests = null;
    dir.deleteSync(recursive: true);
  });

  Future<void> make(String title, String? owner) async =>
      (await Recordings.newFile(title, now: DateTime(2026, 11, 11, 21, 5), owner: owner)).writeAsStringSync('x');
  Future<Set<String>> titles({String? profile}) async => {
    for (final r in await Recordings.list(profile: profile)) r.title,
  };

  test('a very long title, or one with control characters, still makes a file', () async {
    final now = DateTime(2026, 11, 11, 21, 5);
    final long = await Recordings.newFile('Película ${'ñ' * 300}\u0001: fin', now: now);
    final name = long.uri.pathSegments.last;
    expect(utf8.encode(name).length, lessThanOrEqualTo(255));
    expect(name, isNot(contains('\u0001')));
    expect(name, endsWith(' 2026-11-11 21.05.00.ts'));
    long.writeAsStringSync('x');
    expect(long.existsSync(), isTrue);
    expect(
      (await Recordings.newFile('News\u0007 at 9', now: now)).uri.pathSegments.last,
      'News at 9 2026-11-11 21.05.00.ts',
    );
  });

  test('each profile sees the recordings it made, and those from before profiles were noted', () async {
    SharedPreferences.setMockInitialValues({});
    await ProfileStore.instance.load();
    final ana = await ProfileStore.instance.add('Ana'), leo = await ProfileStore.instance.add('Leo');
    await make('Mine', ana.id);
    await make('Theirs', leo.id);
    await make('Old', null);
    expect(await titles(profile: ana.id), {'Mine', 'Old'});
    expect(await titles(profile: leo.id), {'Theirs', 'Old'});
    expect(await titles(profile: Profile.mainId), {'Old'}, reason: 'theirs are theirs, for the main one too');
    expect(await titles(), {'Mine', 'Theirs', 'Old'}, reason: 'with no profile, the device has all');
  });

  test('what a kids profile recorded is for all but the kids; what a deleted one left, for the main one', () async {
    SharedPreferences.setMockInitialValues({});
    final store = ProfileStore.instance;
    await store.load();
    final ana = await store.add('Ana'), leo = await store.add('Leo'), gone = await store.add('Gone');
    final kid = await store.add('Kid', kids: true), other = await store.add('Other kid', kids: true);
    await make('Cartoon', kid.id);
    await make('Match', leo.id);
    await make('Film', gone.id);
    for (final p in [Profile.mainId, ana.id]) {
      expect(await titles(profile: p), {'Cartoon'});
    }
    expect(await titles(profile: other.id), isEmpty);

    await store.remove(gone.id);
    expect(await titles(profile: Profile.mainId), {'Cartoon', 'Film'});
    expect(await titles(profile: ana.id), {'Cartoon'}, reason: 'it may have been private');
    expect(await titles(profile: kid.id), {'Cartoon'});

    // The main one made a kids profile has no Recordings: they are not left for nobody
    await store.update(store.profiles.first.copyWith(kids: true));
    expect(await titles(profile: ana.id), {'Cartoon', 'Film'});
    expect(await titles(profile: leo.id), {'Cartoon', 'Match', 'Film'});
    expect(await titles(profile: kid.id), {'Cartoon'});
  });

  test('a title of nothing a file name may have is named in the app language', () async {
    final now = DateTime(2026, 11, 11, 21, 5);
    expect(
      (await Recordings.newFile(':/*?', now: now, untitled: 'Canal')).uri.pathSegments.last,
      'Canal 2026-11-11 21.05.00.ts',
    );
  });

  test('two of one name at once go into two files, each with a name the list reads', () async {
    final now = DateTime(2026, 11, 11, 21, 5, 59);
    // The same channel in two playlists, or a main one and a backup, recording the same match
    final files = await Future.wait([for (var i = 0; i < 3; i++) Recordings.newFile('La 1 - Match', now: now)]);
    expect(
      [for (final f in files) f.uri.pathSegments.last],
      [
        'La 1 - Match 2026-11-11 21.05.59.ts',
        'La 1 - Match 2026-11-11 21.06.00.ts',
        'La 1 - Match 2026-11-11 21.06.01.ts',
      ],
    );
    // Some devices take these for the same file
    expect((await Recordings.newFile('LA 1 - Match', now: now)).path, endsWith('21.06.02.ts'));
    // One there from before this run of the app
    File('${dir.path}/News 2026-11-11 21.05.59.ts').writeAsStringSync('x');
    expect((await Recordings.newFile('News', now: now)).path, endsWith('News 2026-11-11 21.06.00.ts'));
    for (final f in files) {
      f.writeAsStringSync('x');
    }
    expect((await Recordings.list()).where((r) => r.title == 'La 1 - Match'), hasLength(3));
  });
}
