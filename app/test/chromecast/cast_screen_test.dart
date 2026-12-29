// The cast's remote: its media keys, what it shows in another profile than the one that cast, and
// where "Play here" goes on.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/chromecast/cast_discovery.dart';
import 'package:iptv_player/chromecast/cast_session.dart';
import 'package:iptv_player/chromecast/chromecast_service.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/l10n/app_localizations.dart';
import 'package:iptv_player/player/play.dart';
import 'package:iptv_player/ui/cast_screen.dart';
import 'package:iptv_player/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_cast_receiver.dart';

PlayItem _episode(int n) => PlayItem(
  url: 'http://provider.test/series/u/p/$n.mp4',
  title: 'Series',
  ref: MediaRef(kind: MediaKind.episode, id: '$n', title: 'Episode $n'),
);

const _film = PlayItem(
  url: 'http://provider.test/movie/u/p/1.mp4',
  title: 'Film for grown-ups',
  subtitle: 'Not for kids',
  ref: MediaRef(kind: MediaKind.movie, id: '1', title: 'Film for grown-ups'),
);

void main() {
  final service = ChromecastService.instance;

  setUp(() {
    HttpOverrides.global = null; // real sockets
    SharedPreferences.setMockInitialValues({});
    currentLibrary.value = Library.fromJson(const {}, playlistId: 'list', profileId: 'parent');
  });
  tearDown(() => currentLibrary.value = null);

  /// The screen of a film cast to a TV that plays it, for [body].
  Future<void> remote(
    WidgetTester tester,
    Future<void> Function(FakeCastReceiver fake, CastSession session) body,
  ) async {
    // The sockets and the session's timers go by the real clock
    final (fake, why) = (await tester.runAsync(FakeCastReceiver.start))!;
    if (fake == null) return markTestSkipped(why);
    final session = (await tester.runAsync(() async {
      final device = ChromecastDevice(id: 'fake', name: 'Fake TV', host: '127.0.0.1', port: fake.port);
      final cast = await service.cast(device, _film);
      await _eventually(() => cast.status.value.phase == CastPhase.playing);
      return cast.session;
    }))!;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: const CastScreen(),
      ),
    );
    await tester.pump();
    await body(fake, session);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(service.stop);
    await tester.runAsync(fake.close);
  }

  testWidgets('the Play and Pause keys each do their own, whatever it does now', (tester) async {
    await remote(tester, (fake, session) async {
      // All of it by the real clock: the key's message goes to the socket at once
      Future<void> press(LogicalKeyboardKey key) => tester.runAsync(() async {
        final before = fake.of('PLAY').length + fake.of('PAUSE').length;
        await tester.sendKeyEvent(key);
        await _eventually(() => fake.of('PLAY').length + fake.of('PAUSE').length > before);
        await _eventually(() => session.status.value.phase.name == fake.playerState.toLowerCase());
      });

      await press(LogicalKeyboardKey.mediaPlay);
      expect(fake.playerState, 'PLAYING');
      await press(LogicalKeyboardKey.mediaPause);
      expect(fake.playerState, 'PAUSED');
      await press(LogicalKeyboardKey.mediaPause);
      expect(fake.playerState, 'PAUSED');
      await press(LogicalKeyboardKey.mediaPlayPause);
      expect(fake.playerState, 'PLAYING');
    });
  });

  testWidgets('in another profile it is only a remote: not what plays, nor "Play here"', (tester) async {
    await remote(tester, (fake, session) async {
      expect(find.text('Film for grown-ups'), findsOneWidget);
      expect(find.text('Play here'), findsOneWidget);

      currentLibrary.value = Library.fromJson(const {}, playlistId: 'list', profileId: 'kid');
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Film for grown-ups'), findsNothing);
      expect(find.text('Not for kids'), findsNothing);
      expect(find.text('Play here'), findsNothing);
      expect(find.text('Stop casting'), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);

      // Opened again since, the same profile and playlist are another copy
      currentLibrary.value = Library.fromJson(const {}, playlistId: 'list', profileId: 'parent');
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Play here'), findsOneWidget);
    });
  });

  group('"Play here"', () {
    const length = Duration(minutes: 100);
    CastStatus at(int minutes, {CastPhase phase = CastPhase.playing, CastEnd? end}) => CastStatus(
      phase: phase,
      position: Duration(minutes: minutes),
      duration: length,
      end: end,
    );

    test('goes on where the TV is, near the end too', () {
      final (items, index) = playHereFrom(const [_film], 0, at(97));
      expect((items[index].start, index), (const Duration(minutes: 97), 0));
      final (early, _) = playHereFrom(const [_film], 0, null, from: const Duration(minutes: 5));
      expect(early.single.start, const Duration(minutes: 5));
    });

    test('a film the TV was through with starts over', () {
      for (final st in [
        at(100, phase: CastPhase.ended, end: CastEnd.finished),
        at(96, phase: CastPhase.ended, end: CastEnd.stopped),
      ]) {
        expect(playHereFrom(const [_film], 0, st).$1.single.start, Duration.zero, reason: '$st');
      }
      final stopped = playHereFrom(const [_film], 0, at(50, phase: CastPhase.ended, end: CastEnd.lost));
      expect(stopped.$1.single.start, const Duration(minutes: 50));
    });

    test('an episode it was through with makes way for the next, the last one starts over', () {
      final queue = [_episode(1), _episode(2)], done = at(100, phase: CastPhase.ended, end: CastEnd.finished);
      final (items, index) = playHereFrom(queue, 0, done);
      expect((index, items[index].start), (1, null));
      final (last, same) = playHereFrom(queue, 1, done);
      expect((same, last[same].start), (1, Duration.zero));
    });
  });
}

Future<void> _eventually(bool Function() check) async {
  final end = DateTime.now().add(const Duration(seconds: 20));
  while (!check()) {
    if (DateTime.now().isAfter(end)) fail('did not happen in time');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
