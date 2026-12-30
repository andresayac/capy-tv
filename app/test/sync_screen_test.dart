// The sync screen: an error goes once something works, and the recovery key's button on a TV.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iptv_player/data/playlists.dart';
import 'package:iptv_player/data/profiles.dart';
import 'package:iptv_player/device.dart';
import 'package:iptv_player/l10n/app_localizations.dart';
import 'package:iptv_player/sync/sync_crypto.dart';
import 'package:iptv_player/sync/sync_service.dart';
import 'package:iptv_player/ui/sync_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: home,
);

void main() {
  testWidgets('an error goes once a later action works', (t) async {
    var up = true;
    final server = MockClient((req) async {
      if (!up) throw http.ClientException('no network');
      final answer = switch ((req.method, req.url.path)) {
        ('GET', '/v1/items') => {'rev': 0, 'epoch': 1, 'items': <Object>[]},
        ('GET', '/v1/devices') => {
          'devices': [
            {'id': 'a', 'device': 'This one', 'seen': '2026-12-01T10:00:00Z', 'current': true},
            // Long to write, whatever the time zone here: it must fit beside the name, or go under it
            {
              'id': 'b',
              'device': 'Phone',
              'seen': DateTime(2026, 12, 20, 10, 30).toUtc().toIso8601String(),
              'current': false,
            },
          ],
        },
        ('DELETE', _) => const <String, Object>{},
        _ => null,
      };
      return http.Response(jsonEncode(answer ?? {'error': 'none'}), answer == null ? 404 : 200);
    });
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      'sync.account': jsonEncode({
        'server': 'https://sync.test/',
        'email': 'ana@example.com',
        'token': 't',
        'keys': SyncKeys.random().toJson(),
      }),
    });
    PlaylistStore.instance.reset();
    await ProfileStore.instance.load();
    final sync = SyncService.instance;
    await http.runWithClient(sync.start, () => server);
    await t.pumpWidget(_app(const SyncScreen()));

    /// The sync's own steps take real time, which the test's clock does not give them.
    Future<void> synced() async {
      for (var i = 0; i < 50 && sync.status != SyncStatus.synced; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      await t.pumpAndSettle();
      expect(sync.status, SyncStatus.synced);
    }

    await synced();

    const unreachable = "Can't reach the sync server";
    up = false;
    await t.ensureVisible(find.byTooltip('Sign out'));
    await t.tap(find.byTooltip('Sign out'));
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byType(Dialog), matching: find.text('Sign out')));
    await t.pumpAndSettle();
    expect(find.text(unreachable), findsOneWidget);

    up = true;
    await t.ensureVisible(find.text('Sync now'));
    await t.tap(find.text('Sync now'));
    await t.pump();
    await synced();
    expect(find.text(unreachable), findsNothing);
    await t.runAsync(sync.signOut);
    // The live socket looks for a server there is none of, which takes as long as the network says:
    // its limit ends here, whether that has failed yet or not
    await t.pump(const Duration(seconds: 21));
  });

  testWidgets("on a TV the recovery key's button has the focus from the start, and answers a while later", (t) async {
    isTv = true;
    addTearDown(() => isTv = false);
    await t.pumpWidget(_app(const Scaffold()));
    unawaited(showRecoveryKey(t.element(find.byType(Scaffold)), RecoveryKey.random()));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    final button = find.widgetWithText(TextButton, "I've written it down");
    expect(Focus.of(t.element(find.text("I've written it down"))).hasPrimaryFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(button, findsOneWidget, reason: 'an OK too many does not close it');
    await t.pump(const Duration(seconds: 3));
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(button, findsNothing);
  });
}
