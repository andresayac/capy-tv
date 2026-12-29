// The proxy a page's address may choose (?imgproxy=): only one here, as every film's address goes
// through it with the provider's user and password.
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/data/app_url_proxy.dart';

void main() {
  test("the page's own server and this computer are taken", () {
    for (final p in [
      '/i',
      '/capytv/i',
      'http://127.0.0.1:8093/i',
      'http://localhost:8093/i',
      'http://[::1]:8093/i',
      'http://localhost',
    ]) {
      expect(mayProxyThrough(p), isTrue, reason: p);
    }
  });

  test('anywhere else is refused, however it is written', () {
    for (final p in [
      '',
      'i',
      'https://evil.example/i',
      'http://evil.example/i',
      '//evil.example/i',
      r'/\evil.example/i',
      'http://localhost.evil.example/i',
      'http://127.0.0.1.evil.example/i',
      'http://localhost@evil.example/i',
      'http://127.0.0.1:8093@evil.example/i',
      r'http://127.0.0.1\@evil.example/i',
      ' https://evil.example/i',
      'https://evil.example/http://127.0.0.1:8093/i',
      'javascript:alert(1)',
    ]) {
      expect(mayProxyThrough(p), isFalse, reason: p);
    }
  });
}
