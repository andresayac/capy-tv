// Run on the VM and in a browser: dart:io's InternetAddress throws there, which made the sign-in
// button of the web app do nothing with a server on plain http.
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/sync/sync_client.dart';

void main() {
  test('an address on the local network may be plain http, any other may not', () {
    for (final host in [
      'localhost', 'nas.local', 'nas.tail1234.ts.net', //
      '127.0.0.1', '10.0.0.5', '172.16.0.1', '172.31.255.1', '192.168.1.20', '169.254.7.7', '100.64.0.1',
      '[::1]', '[fe80::1]', '[fe80::1%25eth0]', '[febf::1]',
    ]) {
      expect(SyncClient.parseServer('http://$host:8080')?.port, 8080, reason: host);
    }
    for (final host in [
      'sync.example.com', '10.example.com', 'nas', //
      '8.8.8.8', '172.15.0.1', '172.32.0.1', '192.169.1.1', '169.253.1.1', '100.63.0.1', '100.128.0.1',
      '[2001:db8::1]', '[fec0::1]', '[::2]',
    ]) {
      expect(SyncClient.parseServer('http://$host:8080'), isNull, reason: host);
    }
  });
}
