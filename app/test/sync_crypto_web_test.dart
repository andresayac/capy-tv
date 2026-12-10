// Run on the VM and in a browser: login wraps plain JSON, while synced lists are gzip-compressed.
// A native-only gzip codec can let login succeed and still make every list unreadable on web.
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/sync/sync_crypto.dart';

void main() {
  final keys = SyncKeys(encKey: List.filled(32, 1), idKey: List.filled(32, 2));

  test('opens an existing native sync item in a browser', () async {
    // A fixed native vector, also read by the Samsung TV's implementation.
    const sealed = 'J1CMS2Ve4nQNMQgMU4+taClhm0/fR+i2zKtRljOcXBgDaXB4X+3jpdgQHf+H4grVxF6+EHHrCWuK0VVhAQfJSMWe6FvGOZXh';
    expect(await keys.open('item-1', sealed), {'name': 'Kitchen', 'n': 2});
    await expectLater(keys.open('another-item', sealed), throwsA(anything));
  });

  test('seals and reads playlist credentials and favorites in a browser', () async {
    final id = await keys.itemId('playlist/browser');
    final data = {
      'v': 1,
      'key': 'playlist/browser',
      'at': 123,
      'data': {
        'id': 'browser',
        'name': 'Películas y televisión',
        'type': 'xtream',
        'url': 'https://provider.example',
        'username': 'test-user',
        'password': 'test-password',
      },
    };
    final sealed = await keys.seal(id, data);
    expect(await keys.open(id, sealed), data);
    final favorites = {
      'favorites': ['movie/42'],
      'progress': 1234,
    };
    expect(await keys.open('library/browser', await keys.seal('library/browser', favorites)), favorites);
  });
}
