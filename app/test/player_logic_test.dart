// The player screen's own logic, with a player that does as each test says (support/fake_player):
// another copy when one does not open, a frozen channel opened again, a film resumed where it was
// left, the next episode at the end of one, and what a tap or a click on the picture does.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/data/models.dart';
import 'package:iptv_player/data/profiles.dart';
import 'package:iptv_player/data/settings.dart';
import 'package:iptv_player/device.dart';
import 'package:iptv_player/l10n/app_localizations.dart';
import 'package:iptv_player/player/play.dart';
import 'package:iptv_player/player/player_screen.dart';
import 'package:iptv_player/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_player.dart';

late AppSettings _settings;
late Library _library;

const _film = Movie(id: '5', name: 'A Film', extension: 'mkv');
const _channel = LiveChannel(id: '9', name: 'News 24', epgId: 'news.tv');
const _show = Series(id: 's', name: 'A Show');

Future<FakePlayer> _play(
  WidgetTester t,
  List<PlayItem> items, {
  FakePlayer? player,
  FakePlayer Function()? next,
}) async {
  final fake = player ?? FakePlayer();
  final navigator = GlobalKey<NavigatorState>();
  await t.pumpWidget(
    SettingsScope(
      settings: _settings,
      child: MaterialApp(
        navigatorKey: navigator,
        theme: buildTheme(),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) => LibraryScope(library: _library, child: child!),
        home: const Scaffold(),
      ),
    ),
  );
  navigator.currentState!.push(
    MaterialPageRoute<void>(
      builder: (_) => PlayerScreen(
        engine: FakeEngine(fake, next: next),
        items: items,
        library: _library,
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 500));
  await t.pump(const Duration(milliseconds: 500));
  return fake;
}

/// Lets [time] go by, a second at a time, as the player's timers and checks would see it.
Future<void> _wait(WidgetTester t, Duration time) async {
  for (var s = 0; s < time.inSeconds; s++) {
    await t.pump(const Duration(seconds: 1));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform_views, (_) async => null);
    SharedPreferences.setMockInitialValues({});
    _settings = await AppSettings.load();
    _library = await Library.load('test', mainProfileId);
    await ProfileStore.instance.load();
    isTv = true;
  });

  tearDown(() => isTv = false);

  testWidgets('a copy that does not open gives way to the next one', (t) async {
    final fake = await _play(t, [
      PlayItem(
        url: 'http://a.example/movie/5.mkv',
        title: 'A Film',
        ref: MediaRef.movie(_film),
        alternates: const [PlayItem(url: 'http://b.example/movie/5.mkv', title: 'A Film')],
      ),
    ], player: FakePlayer(starts: (url) => url.startsWith('http://b.')));
    await _wait(t, const Duration(seconds: 3));
    expect([for (final m in fake.opened) Uri.parse(m.uri).host], ['a.example', 'b.example']);
    expect(find.text('Video not available'), findsNothing, reason: 'the other copy plays');
  });

  group('a player blocked by what it opens', () {
    PlayItem film(String url, {List<PlayItem> others = const []}) =>
        PlayItem(url: url, title: 'A Film', ref: MediaRef.movie(_film), alternates: others);

    testWidgets('makes way for a new one on Retry, where the film was left', (t) async {
      await _library.record(
        MediaRef.movie(_film),
        position: const Duration(minutes: 40),
        duration: const Duration(hours: 2),
      );
      final fresh = FakePlayer();
      final fake = await _play(
        t,
        [film('http://x/movie/5.mkv')],
        player: FakePlayer(blocks: (_) => true),
        next: () => fresh,
      );
      await _wait(t, const Duration(seconds: 21));
      expect(find.text('Retry'), findsOneWidget);
      expect(fresh.opened, isEmpty, reason: 'the first may yet start: nothing is done until asked');
      await t.tap(find.text('Retry'));
      await _wait(t, const Duration(seconds: 4));
      expect(fake.opened, hasLength(1));
      expect(fresh.opened.single.start, const Duration(minutes: 40));
      expect(find.text('Retry'), findsNothing, reason: 'it plays');
    });

    testWidgets('does not keep another copy from playing', (t) async {
      final fresh = FakePlayer();
      await _play(
        t,
        [
          film(
            'http://c.example/5.mkv',
            others: const [PlayItem(url: 'http://d.example/5.mkv', title: 'A Film')],
          ),
        ],
        player: FakePlayer(blocks: (_) => true),
        next: () => fresh,
      );
      await _wait(t, const Duration(seconds: 16));
      expect(fresh.opened.single.uri, 'http://d.example/5.mkv');
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('a film that is a .ts is given longer to start', (t) async {
      await _play(
        t,
        [film('http://x/movie/5.ts')],
        player: FakePlayer(blocks: (_) => true),
        next: FakePlayer.new,
      );
      await _wait(t, const Duration(seconds: 40));
      expect(find.text('Retry'), findsNothing);
      await _wait(t, const Duration(seconds: 8));
      expect(find.text('Retry'), findsOneWidget);
    });

    for (final (sends, says) in [(true, 'The provider is sending it'), (false, "Your provider isn't sending it")]) {
      testWidgets('says "$says" when that is so', (t) async {
        await http.runWithClient(
          () async {
            await _play(
              t,
              [film('http://x/movie/5.mkv')],
              player: FakePlayer(blocks: (_) => true),
              next: FakePlayer.new,
            );
            await _wait(t, const Duration(seconds: 23));
            expect(find.textContaining(says), findsOneWidget);
          },
          () => MockClient.streaming(
            (_, _) async => http.StreamedResponse(sends ? Stream.value([71]) : const Stream.empty(), 206),
          ),
        );
      });
    }
  });

  testWidgets('a live channel whose picture froze is opened again', (t) async {
    final fake = await _play(t, [
      PlayItem(url: 'http://x/live/9.ts', title: 'News 24', ref: MediaRef.channel(_channel)),
    ]);
    expect(fake.opened, hasLength(1));
    // Its time stops where it was: past the stall limit, and the pause before trying again
    await _wait(t, const Duration(seconds: 18));
    expect(fake.opened.length, greaterThanOrEqualTo(2), reason: 'opened again after it froze');
    expect(fake.opened.last.uri, 'http://x/live/9.ts');
  });

  testWidgets('a film left half way opens where it was, not at the start and then a jump', (t) async {
    final ref = MediaRef.movie(_film);
    await _library.record(ref, position: const Duration(minutes: 40), duration: const Duration(hours: 2));
    final fake = await _play(t, [PlayItem(url: 'http://x/movie/5.mkv', title: 'A Film', ref: ref)]);
    await _wait(t, const Duration(seconds: 2));
    expect(fake.opened.single.start, const Duration(minutes: 40));
    expect(fake.seeks, isEmpty);
  });

  testWidgets('at the end of an episode the next one starts', (t) async {
    const one = Episode(id: 'e1', season: 1, number: 1, title: 'Pilot');
    const two = Episode(id: 'e2', season: 1, number: 2, title: 'Second');
    final fake = await _play(t, [
      PlayItem(url: 'http://x/series/e1.mkv', title: 'A Show', ref: MediaRef.episode(_show, one)),
      PlayItem(url: 'http://x/series/e2.mkv', title: 'A Show', ref: MediaRef.episode(_show, two)),
    ], player: FakePlayer(length: const Duration(minutes: 45)));
    fake.end();
    await _wait(t, const Duration(seconds: 3));
    expect([for (final m in fake.opened) m.uri], ['http://x/series/e1.mkv', 'http://x/series/e2.mkv']);
  });

  group('a tap on the picture', () {
    final film = [PlayItem(url: 'http://x/movie/5.mkv', title: 'A Film', ref: MediaRef.movie(_film))];
    Finder labelled(String label) => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label);
    final pause = labelled('Pause');
    final back10 = labelled('Back 10 seconds');

    /// Lets the controls hide by themselves, the film playing on.
    Future<void> untilHidden(WidgetTester t, FakePlayer fake) async {
      for (var s = 2; s < 9; s++) {
        fake.moveTo(Duration(seconds: s));
        await t.pump(const Duration(seconds: 1));
      }
      await t.pump(const Duration(milliseconds: 500)); // their fade
      expect(pause.hitTestable(), findsNothing, reason: 'hidden');
    }

    setUp(() => isTv = false);

    testWidgets('shows the controls at once, and one on pause soon after pauses', (t) async {
      final fake = await _play(t, film);
      await untilHidden(t, fake);
      await t.tapAt(t.getCenter(pause));
      await t.pump(const Duration(milliseconds: 50));
      expect(pause.hitTestable(), findsOneWidget, reason: 'no wait for a second tap');
      await t.tapAt(t.getCenter(pause));
      await t.pump(const Duration(milliseconds: 50));
      expect(fake.state.playing, isFalse);
    });

    testWidgets('between the buttons keeps the controls, and away from them hides them', (t) async {
      final fake = await _play(t, film);
      final gap = Offset((t.getRect(back10).right + t.getRect(pause).left) / 2, t.getCenter(pause).dy);
      await t.tapAt(gap);
      await t.pump(const Duration(seconds: 1));
      expect(pause.hitTestable(), findsOneWidget, reason: 'a tap that missed play');
      expect(fake.state.playing, isTrue);
      await t.tapAt(Offset(t.getRect(back10).left - 120, t.getCenter(pause).dy));
      await t.pump(const Duration(milliseconds: 500));
      await t.pump(const Duration(milliseconds: 500));
      expect(pause.hitTestable(), findsNothing);
    });

    testWidgets('with a mouse plays or pauses, but a double click does not', (t) async {
      final fake = await _play(t, film);
      final picture = Offset(t.getRect(back10).left - 120, t.getCenter(pause).dy);
      await t.tapAt(picture, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 400));
      expect(fake.state.playing, isFalse);
      await t.tapAt(picture, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 100));
      await t.tapAt(picture, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 400));
      expect(fake.state.playing, isFalse, reason: 'a double click is full screen');
      await t.pump(const Duration(seconds: 3)); // what it noted of the stream gets saved
    });
  });
}
