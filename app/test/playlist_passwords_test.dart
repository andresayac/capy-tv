// A password the device's secure storage no longer gives back (Android drops an entry it cannot
// open, rather than say so) is noted as lost, not taken for an empty one that sync would spread.
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/data/playlists.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an account whose password is gone from secure storage has it lost, not empty', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final store = PlaylistStore.instance..reset();
    await store.add(
      const Playlist(
        id: 'acc',
        name: 'Panel',
        type: PlaylistType.xtream,
        url: 'http://tv.example',
        username: 'ana',
        password: 's3cret',
      ),
    );
    await store.add(
      const Playlist(id: 'list', name: 'Free', type: PlaylistType.m3u, url: 'http://lists.example/a.m3u'),
    );

    FlutterSecureStorage.setMockInitialValues({}); // the entry dropped, the preferences as they were
    store.reset();
    final loaded = await store.load();
    expect(loaded.firstWhere((p) => p.id == 'acc').password, '');
    expect(store.lostPasswords, {'acc'}, reason: 'an M3U list has no password to lose');
  });

  test('a playlist deleted takes with it what every profile kept of it, and only that', () async {
    SharedPreferences.setMockInitialValues({
      'ai.picks.gone.main': '{}',
      'tmdbMisses.gone': '{}',
      'live.category.gone.main': 'News',
      'ai.picks.gone2.main': '{}',
      'tmdbMisses.gone2': '{}',
    });
    FlutterSecureStorage.setMockInitialValues({});
    final store = PlaylistStore.instance..reset();
    const list = Playlist(id: 'gone', name: 'Free', type: PlaylistType.m3u, url: 'http://lists.example/a.m3u');
    await store.add(list);
    await store.add(const Playlist(id: 'gone2', name: 'Other', type: PlaylistType.m3u, url: 'http://x.example/b.m3u'));
    const channel = MediaRef(kind: MediaKind.live, id: '1', title: 'A', url: 'http://s/live/ana/s3cret/1.ts');
    final open = await Library.load('gone', mainProfileId);
    await open.record(channel);
    await (await Library.load('gone', 'leo')).record(channel);
    await (await Library.load('gone2', mainProfileId)).record(channel);

    await store.remove(list);
    await open.record(channel); // a TV still playing it
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), {'playlists', 'library.gone2', 'ai.picks.gone2.main', 'tmdbMisses.gone2'});

    // Back from a backup, with its id: its library is kept again
    await store.add(list);
    await (await Library.load('gone', mainProfileId)).record(channel);
    expect(prefs.getKeys(), contains('library.gone'));
  });
}
