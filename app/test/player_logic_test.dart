// The player screen's own logic, with a player that does as each test says (support/fake_player):
// another copy when one does not open, a frozen channel opened again, a film resumed where it was
// left, the next episode at the end of one, and what a tap or a click on the picture does.
import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iptv_player/data/catalog.dart';
import 'package:iptv_player/data/combined.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/data/models.dart';
import 'package:iptv_player/data/profiles.dart';
import 'package:iptv_player/data/settings.dart';
import 'package:iptv_player/data/source.dart';
import 'package:iptv_player/data/xtream.dart';
import 'package:iptv_player/device.dart';
import 'package:iptv_player/l10n/app_localizations.dart';
import 'package:iptv_player/player/audio_guard.dart';
import 'package:iptv_player/player/background_recorder.dart';
import 'package:iptv_player/player/pip.dart';
import 'package:iptv_player/player/play.dart';
import 'package:iptv_player/player/player_screen.dart';
import 'package:iptv_player/player/record_relay.dart';
import 'package:iptv_player/player/recording_scheduler.dart';
import 'package:iptv_player/remote/remote_input.dart';
import 'package:iptv_player/ui/common.dart';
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

class _Engine extends FakeEngine {
  _Engine(super.player);

  @override
  Future<void> dispose() => player.stop();
}

/// A provider with these channels.
class _Channels implements ContentSource {
  _Channels(this.all);

  final List<LiveChannel> all;

  @override
  Future<List<LiveChannel>> liveChannels([String? categoryId]) async => all;
  @override
  Future<List<Movie>> movies([String? categoryId]) async => const [];
  @override
  Future<List<Series>> series([String? categoryId]) async => const [];
  @override
  String liveUrl(LiveChannel c) => 'http://x/live/${c.id}.ts';
  @override
  Map<String, String> headersFor(String url) => const {'User-Agent': 'tv'};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A provider that takes three seconds to say it has no such series.
class _SlowSource implements ContentSource {
  var asked = 0;

  @override
  Future<SeriesDetail> seriesDetail(Series s) {
    asked++;
    return Future.delayed(const Duration(seconds: 3), () => throw const SourceException(SourceError.timeout));
  }

  @override
  String episodeUrl(Episode e) => 'http://x/series/${e.id}.mkv';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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

  group('a channel by its number', () {
    // Two providers in one list, each numbering its own: news on the first two, sport on the rest
    const all = [
      LiveChannel(id: '0~1', name: 'News 1', number: 1, categoryId: '0~n'),
      LiveChannel(id: '0~2', name: 'News 2', number: 2, categoryId: '0~n'),
      LiveChannel(id: '0~3', name: 'Sport 12', number: 12, categoryId: '0~s'),
      LiveChannel(id: '0~4', name: 'Sport 13', number: 13, categoryId: '0~s'),
      LiveChannel(id: '1~1', name: 'Other 1', number: 1, categoryId: '1~n'),
      LiveChannel(id: '1~2', name: 'Other 12', number: 12, categoryId: '1~n'),
    ];
    PlayItem item(LiveChannel c) => PlayItem(url: 'http://x/live/${c.id}.ts', title: c.name, ref: MediaRef.channel(c));

    Future<FakePlayer> news(WidgetTester t) async {
      final catalog = Catalog(_Channels(all));
      await catalog.load();
      currentCatalog.value = catalog;
      addTearDown(() => currentCatalog.value = null);
      return _play(t, [item(all[0]), item(all[1])]);
    }

    Future<void> type(WidgetTester t, List<LogicalKeyboardKey> keys) async {
      for (final k in keys) {
        await t.sendKeyEvent(k);
        await t.pump(const Duration(milliseconds: 200));
      }
    }

    test('is the one being zapped through, or else of the same provider', () {
      final queue = [item(all[0]), item(all[1])];
      expect(channelNumbered(1, all, queue, queue.first)?.name, 'News 1');
      expect(channelNumbered(12, all, queue, queue.first)?.name, 'Sport 12');
      expect(channelNumbered(12, all, [item(all[4])], item(all[4]))?.name, 'Other 12');
      expect(channelNumbered(1, all, [item(all[4])], item(all[4]))?.name, 'Other 1');
      expect(channelNumbered(99, all, queue, queue.first), isNull);
    });

    testWidgets('typed on the remote opens once whole, with its category to zap through', (t) async {
      final fake = await news(t);
      await type(t, [LogicalKeyboardKey.digit1]);
      expect(find.text('1'), findsOneWidget);
      await type(t, [LogicalKeyboardKey.numpad2]);
      expect(find.text('12'), findsOneWidget);
      expect(find.text('Sport 12'), findsOneWidget, reason: 'the channel it is so far');
      expect(fake.opened, hasLength(1), reason: 'not before it is known to be whole');
      await _wait(t, const Duration(seconds: 3));
      expect(find.text('12'), findsNothing);
      expect(fake.opened.last.uri, 'http://x/live/0~3.ts');
      expect(fake.opened.last.httpHeaders, containsPair('User-Agent', 'tv'));
      await t.sendKeyEvent(LogicalKeyboardKey.channelUp);
      await _wait(t, const Duration(seconds: 4)); // with what it notes of how the stream started
      expect(fake.opened.last.uri, 'http://x/live/0~4.ts');
    });

    testWidgets('goes at once with OK, and Back takes it away', (t) async {
      final fake = await news(t);
      await type(t, [LogicalKeyboardKey.digit2, LogicalKeyboardKey.escape]);
      await _wait(t, const Duration(seconds: 3));
      expect(fake.opened, hasLength(1));
      expect(find.byType(PlayerScreen), findsOneWidget, reason: 'and does not leave');
      await type(t, [LogicalKeyboardKey.digit2, LogicalKeyboardKey.select]);
      await t.pump(const Duration(milliseconds: 400));
      expect(fake.opened.last.uri, 'http://x/live/0~2.ts');
      await _wait(t, const Duration(seconds: 4));
    });

    testWidgets('that no channel has is said, and the one playing goes on', (t) async {
      final fake = await news(t);
      await type(t, [LogicalKeyboardKey.digit9, LogicalKeyboardKey.digit9]);
      await t.pump(const Duration(milliseconds: 1600));
      expect(find.text('No channel 99'), findsOneWidget);
      await _wait(t, const Duration(seconds: 3));
      expect(find.text('No channel 99'), findsNothing);
      expect(fake.opened, hasLength(1));
    });

    testWidgets('0 goes back to the channel before, not to those only passed, and again to this', (t) async {
      final fake = await news(t);
      Future<void> zero() async {
        await type(t, [LogicalKeyboardKey.digit0]);
        await _wait(t, const Duration(seconds: 3));
      }

      await zero();
      expect(fake.opened, hasLength(1), reason: 'none before');
      await type(t, [LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2]);
      await _wait(t, const Duration(seconds: 3));
      await zero();
      expect(fake.opened.last.uri, 'http://x/live/0~1.ts');
      await t.sendKeyEvent(LogicalKeyboardKey.channelUp);
      await _wait(t, const Duration(seconds: 1));
      expect(fake.opened.last.uri, 'http://x/live/0~2.ts', reason: 'its queue is back too');
      await t.sendKeyEvent(LogicalKeyboardKey.mediaLast);
      await _wait(t, const Duration(seconds: 4));
      expect(fake.opened.last.uri, 'http://x/live/0~1.ts');
    });

    testWidgets('is not asked for in a film', (t) async {
      final fake = await _play(t, [PlayItem(url: 'http://x/movie/5.mkv', title: 'A Film', ref: MediaRef.movie(_film))]);
      await type(t, [LogicalKeyboardKey.digit1]);
      await _wait(t, const Duration(seconds: 3));
      expect(fake.opened, hasLength(1));
      expect(find.textContaining('No channel'), findsNothing);
    });
  });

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

  group('a recording scheduled of the channel that plays', () {
    PlayItem channel(String url) => PlayItem(url: url, title: 'News 24', ref: MediaRef.channel(_channel));

    testWidgets('is offered what the player gets, unless that is HLS', (t) async {
      await _play(t, [channel('http://x/live/9.m3u8')]);
      expect(RecordingScheduler.instance.watched!.canCarry, isFalse, reason: 'known before anything is stopped for it');
      await _play(t, [channel('http://x/live/9.ts')]);
      expect(RecordingScheduler.instance.watched!.canCarry, isTrue);
      await _wait(t, const Duration(seconds: 3)); // what it notes of how the stream started
    });

    testWidgets('is not offered the channel before as the one zapped to and not open yet', (t) async {
      const other = LiveChannel(id: '10', name: 'Sports');
      final fake = await _play(t, [
        channel('http://x/live/9.ts'),
        PlayItem(url: 'http://x/live/10.ts', title: 'Sports', ref: MediaRef.channel(other)),
      ]);
      // The picture froze: up to a moment before the channel is opened again
      await _wait(t, const Duration(seconds: 11));
      while (find.textContaining('econnecting').evaluate().isEmpty) {
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pump(const Duration(milliseconds: 800));
      expect(fake.opened, hasLength(1));
      await t.sendKeyEvent(LogicalKeyboardKey.channelUp);
      await t.pump(const Duration(milliseconds: 250));
      expect([for (final m in fake.opened) m.uri], ['http://x/live/9.ts', 'http://x/live/9.ts']);
      expect(RecordingScheduler.instance.watched!.channelId, '9');
      await _wait(t, const Duration(seconds: 3));
      expect(fake.opened.last.uri, 'http://x/live/10.ts');
      expect(RecordingScheduler.instance.watched!.channelId, '10');
    });

    testWidgets('stays with the player through a cut, goes its own way once it gives up, and comes back on Retry', (
      t,
    ) async {
      RelayTap.stall = const Duration(milliseconds: 100);
      addTearDown(() => RelayTap.stall = const Duration(seconds: 60));
      final dir = Directory.systemTemp.createTempSync('tapped');
      addTearDown(() => dir.deleteSync(recursive: true));
      await _play(t, [channel('http://127.0.0.1:1/live/9.ts')]);
      final tap = RecordingScheduler.instance.watched!;
      // Real time and sockets for the relay; the player's own time goes by with the pumps
      Future<void> really(Duration time) => t.runAsync(() => Future<void>.delayed(time));
      final recorder = (await t.runAsync(() => tap.recordInto(File('${dir.path}/a.ts'))))!;
      RecorderEnd? ended;
      await t.runAsync(() async => unawaited(recorder.done.then((how) => ended = how)));

      await _wait(t, const Duration(seconds: 60)); // nothing comes: the player opens it again and again
      await really(const Duration(milliseconds: 500));
      expect(find.text('Retry'), findsNothing);
      expect(ended, isNull);
      expect(RecordingScheduler.instance.watched, same(tap));

      await _wait(t, const Duration(seconds: 60));
      expect(find.text('Retry'), findsOneWidget);
      await really(const Duration(milliseconds: 500));
      expect(ended, RecorderEnd.released);

      await t.tap(find.text('Retry'));
      await _wait(t, const Duration(seconds: 1));
      final again = RecordingScheduler.instance.watched!;
      expect(again, isNot(same(tap)), reason: 'one the recording was not let go by');
      expect(again.canCarry, isTrue);
      expect(tap.canCarry, isFalse);
      await _wait(t, const Duration(seconds: 3)); // what it notes of how the stream started
      await t.pumpWidget(const SizedBox());
      await really(const Duration(milliseconds: 200)); // the relay closes, and its file with it
    });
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

  final film = PlayItem(url: 'http://x/movie/5.mkv', title: 'A Film', ref: MediaRef.movie(_film));
  final channel = PlayItem(url: 'http://x/live/9.ts', title: 'News 24', ref: MediaRef.channel(_channel));
  List<PlayItem> episodes({Duration? start}) => [
    for (final n in [1, 2])
      PlayItem(
        url: 'http://x/series/e$n.mkv',
        title: 'A Show',
        start: n == 1 ? start : null,
        ref: MediaRef.episode(_show, Episode(id: 'e$n', season: 1, number: n, title: 'Part $n')),
      ),
  ];
  const asked = 'Retry';

  testWidgets('one failure said twice is one: the next copy is not passed over', (t) async {
    final fake = await _play(t, [
      PlayItem(
        url: 'http://a3.example/5.mkv',
        title: 'A Film',
        ref: MediaRef.movie(_film),
        pinned: true,
        alternates: const [
          PlayItem(url: 'http://b3.example/5.mkv', title: 'A Film'),
          PlayItem(url: 'http://c3.example/5.mkv', title: 'A Film'),
        ],
      ),
    ], player: FakePlayer(errors: 2, starts: (url) => !url.startsWith('http://a')));
    await _wait(t, const Duration(seconds: 3));
    expect([for (final m in fake.opened) Uri.parse(m.uri).host], ['a3.example', 'b3.example']);
  });

  testWidgets('a channel that does not open is tried once more before saying so, however many errors', (t) async {
    final fake = await _play(t, [channel], player: FakePlayer(errors: 2, starts: (_) => false));
    expect(find.text(asked), findsNothing);
    await _wait(t, const Duration(seconds: 3));
    expect(fake.opened, hasLength(2));
    expect(find.text(asked), findsOneWidget);
  });

  testWidgets('a film cut again and again is not blamed on the decoder, and Retry goes on from there', (t) async {
    final fake = await _play(t, [film]);
    await _wait(t, const Duration(seconds: 2));
    for (final m in [10, 12, 14]) {
      fake.moveTo(Duration(minutes: m));
      await t.pump();
      fake.cut();
      await _wait(t, const Duration(seconds: 7));
    }
    expect(fake.opened, hasLength(3));
    expect(find.text(asked), findsOneWidget);
    expect(find.textContaining('Video decoder'), findsNothing, reason: 'its picture did play');
    await t.tap(find.text(asked));
    await _wait(t, const Duration(seconds: 2));
    expect(fake.opened.last.start, const Duration(minutes: 14));
  });

  testWidgets('the next episode picked as a cut one is opened again starts where it should', (t) async {
    final fake = await _play(t, episodes(), player: FakePlayer(length: const Duration(minutes: 45)));
    await _wait(t, const Duration(seconds: 2));
    fake.moveTo(const Duration(minutes: 30));
    await t.pump();
    fake.cut();
    await t.pump(const Duration(milliseconds: 300));
    await t.sendKeyEvent(LogicalKeyboardKey.mediaTrackNext);
    await _wait(t, const Duration(seconds: 6));
    expect(
      [for (final m in fake.opened) (m.uri, m.start)],
      [('http://x/series/e1.mkv', null), ('http://x/series/e2.mkv', null)],
    );
  });

  testWidgets('where another device left it counts once: after that, where it was left here', (t) async {
    final fake = await _play(t, episodes(start: const Duration(minutes: 20)));
    await _wait(t, const Duration(seconds: 2));
    fake.moveTo(const Duration(minutes: 80));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.mediaTrackNext);
    await _wait(t, const Duration(seconds: 2));
    await t.sendKeyEvent(LogicalKeyboardKey.mediaTrackPrevious);
    await _wait(t, const Duration(seconds: 2));
    expect([for (final m in fake.opened) m.start], [const Duration(minutes: 20), null, const Duration(minutes: 80)]);
  });

  testWidgets('where another device left it still counts for another copy of it', (t) async {
    final fake = await _play(t, [
      PlayItem(
        url: 'http://a4.example/5.mkv',
        title: 'A Film',
        ref: MediaRef.movie(_film),
        pinned: true,
        start: const Duration(minutes: 20),
        alternates: const [PlayItem(url: 'http://b4.example/5.mkv', title: 'A Film')],
      ),
    ], player: FakePlayer(starts: (url) => url.startsWith('http://b')));
    await _wait(t, const Duration(seconds: 2));
    expect(fake.opened.last.start, const Duration(minutes: 20));
  });

  testWidgets('a film played again after its end is said to play', (t) async {
    final fake = await _play(t, [film]);
    await _wait(t, const Duration(seconds: 2));
    fake.end();
    await _wait(t, const Duration(seconds: 1));
    expect(nowPlaying.value, isNull, reason: 'over: the screensaver may come');
    await t.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
    await _wait(t, const Duration(seconds: 1));
    expect(fake.state.playing, isTrue);
    expect(nowPlaying.value?.title, 'A Film');
  });

  testWidgets('the bar shows up to where it has loaded', (t) async {
    final fake = await _play(t, [film]);
    fake.state = fake.state.copyWith(buffer: const Duration(minutes: 41));
    fake.moveTo(const Duration(minutes: 40));
    await t.pump(const Duration(milliseconds: 300));
    final bar = t.widget(find.byWidgetPredicate((w) => '${w.runtimeType}' == '_ProgressBar'));
    expect((bar as dynamic).buffered, const Duration(minutes: 41));
    await _wait(t, const Duration(seconds: 3)); // what it noted of the stream gets saved
  });

  testWidgets("the player's settings say which choice is in use", (t) async {
    await _play(t, [film]);
    await t.tap(find.byIcon(Icons.settings_outlined));
    await _wait(t, const Duration(seconds: 1));
    Focusable choice(String label) =>
        t.widget<Focusable>(find.ancestor(of: find.text(label), matching: find.byType(Focusable)).first);
    expect(choice('+3 dB').selected, isNot(true));
    choice('+3 dB').onTap!();
    await _wait(t, const Duration(seconds: 1));
    expect(choice('+3 dB').selected, isTrue);
  });

  testWidgets('the decoder changed before a film started opens it where it was left', (t) async {
    await _library.record(
      MediaRef.movie(_film),
      position: const Duration(minutes: 40),
      duration: const Duration(hours: 2),
    );
    final fresh = FakePlayer();
    await _play(
      t,
      [film],
      player: FakePlayer(loads: (_) => true),
      next: () => fresh,
    );
    await t.tap(find.byIcon(Icons.settings_outlined));
    await _wait(t, const Duration(seconds: 2));
    await t.scrollUntilVisible(find.text('Software'), 200, scrollable: find.byType(Scrollable).last);
    final software = find.ancestor(of: find.text('Software'), matching: find.byType(Focusable)).first;
    t.widget<Focusable>(software).onTap!();
    await _wait(t, const Duration(seconds: 3));
    expect(fresh.opened.single.start, const Duration(minutes: 40));
  });

  group('with a panel open over the player, the remote stays in it', () {
    bool inFront() => ModalRoute.of(FocusManager.instance.primaryFocus!.context!)!.isCurrent;

    testWidgets('when the channel gives up, and goes to Retry once it closes', (t) async {
      await _play(
        t,
        [channel],
        player: FakePlayer(loads: (_) => true),
        next: () => FakePlayer(loads: (_) => true),
      );
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await _wait(t, const Duration(seconds: 50));
      expect(find.text(asked), findsOneWidget);
      expect(inFront(), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await _wait(t, const Duration(seconds: 1));
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'retry');
    });

    testWidgets('until the time for today is up, which closes it', (t) async {
      final kid = await ProfileStore.instance.add('Kid', kids: true);
      await ProfileStore.instance.update(kid.copyWith(dailyMinutes: 1));
      await ProfileStore.instance.select(kid.id);
      addTearDown(() => ProfileStore.instance.select(Profile.mainId));
      await _play(t, [film]);
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await _wait(t, const Duration(seconds: 65));
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'stopped panel');
      expect(inFront(), isTrue);
      expect(find.byType(PlayerScreen), findsOneWidget);
    });
  });

  group('the app left and come back to', () {
    void states(List<AppLifecycleState> states) => states.forEach(binding.handleAppLifecycleStateChanged);
    void minimise() => states([AppLifecycleState.inactive, AppLifecycleState.hidden]);
    void leave() => states([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    void comeBack() => states([AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);

    tearDown(() {
      binding.resetInternalState();
      Pip.active.value = false;
    });

    testWidgets("a channel that drops in a computer's minimised window is opened again there", (t) async {
      final fake = await _play(t, [channel]);
      await _wait(t, const Duration(seconds: 2));
      minimise();
      fake.cut();
      await _wait(t, const Duration(seconds: 2));
      expect(fake.opened, hasLength(2));
      states([AppLifecycleState.inactive, AppLifecycleState.resumed]);
      fake.moveTo(const Duration(seconds: 3));
      await _wait(t, const Duration(seconds: 1));
      expect(find.textContaining('Reconnecting'), findsNothing);
    });

    testWidgets('a channel slow to start does not start over the launcher, only once back', (t) async {
      final fresh = FakePlayer();
      final fake = await _play(
        t,
        [channel],
        player: FakePlayer(loads: (_) => true),
        next: () => fresh,
      );
      leave();
      await _wait(t, const Duration(seconds: 40));
      expect([fake.opened.length, fresh.opened.length], [1, 0]);
      expect(fake.state.playing, isFalse);
      comeBack();
      await _wait(t, const Duration(seconds: 1));
      expect(fake.opened.length + fresh.opened.length, 2);
    });

    testWidgets('another copy of a film waits for the return too', (t) async {
      final fake = await _play(t, [
        PlayItem(
          url: 'http://a5.example/5.mkv',
          title: 'A Film',
          ref: MediaRef.movie(_film),
          pinned: true,
          alternates: const [PlayItem(url: 'http://b5.example/5.mkv', title: 'A Film')],
        ),
      ], player: FakePlayer(loads: (url) => url.startsWith('http://a')));
      leave();
      fake.fail();
      await _wait(t, const Duration(seconds: 5));
      expect(fake.opened, hasLength(1));
      comeBack();
      await _wait(t, const Duration(seconds: 1));
      expect(fake.opened.last.uri, 'http://b5.example/5.mkv');
      await _wait(t, const Duration(seconds: 3)); // what it noted of the stream gets saved
    });

    testWidgets('a film left just as it opens does not play over the launcher', (t) async {
      final fake = await _play(
        t,
        [film],
        player: FakePlayer(
          loads: (_) {
            leave(); // the player says it plays only after this
            return true;
          },
        ),
      );
      await t.pump();
      expect(fake.opened, hasLength(1));
      expect(fake.state.playing, isFalse);
    });

    testWidgets('a film paused as it loads is not given up on until it is let play', (t) async {
      final fake = await _play(
        t,
        [film],
        player: FakePlayer(loads: (_) => true),
        next: FakePlayer.new,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      expect(fake.state.playing, isFalse);
      await _wait(t, const Duration(seconds: 30));
      expect(find.text(asked), findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await _wait(t, const Duration(seconds: 10));
      expect(find.text(asked), findsNothing, reason: 'its time counts from now');
      await _wait(t, const Duration(seconds: 12));
      expect(find.text(asked), findsOneWidget);
    });

    testWidgets("a channel lets its connection go once the phone's small window is closed", (t) async {
      final fake = await _play(t, [channel]);
      await _wait(t, const Duration(seconds: 2));
      Pip.active.value = true;
      leave(); // Android says so first, the window still there
      await fake.pause(); // as the video widget does
      await t.pump();
      expect(fake.stops, 0);
      Pip.active.value = false;
      Pip.onClosed!();
      await _wait(t, const Duration(seconds: 1));
      expect(fake.stops, 1);
      comeBack();
      await _wait(t, const Duration(seconds: 4));
      expect(fake.opened, hasLength(2));
    });

    testWidgets("closing a computer's small window only pauses", (t) async {
      final fake = await _play(t, [channel]);
      await _wait(t, const Duration(seconds: 2));
      Pip.onClosed!();
      await t.pump();
      expect(fake.state.playing, isFalse);
      expect(fake.stops, 0);
    });

    testWidgets('a film a call paused plays on once back, not over the launcher', (t) async {
      final fake = await _play(t, [film]);
      await _wait(t, const Duration(seconds: 2));
      AudioGuard.say('pause');
      await t.pump();
      expect(fake.state.playing, isFalse);
      leave();
      AudioGuard.say('play');
      await _wait(t, const Duration(seconds: 1));
      expect(fake.state.playing, isFalse, reason: 'nobody sees it, and nothing there stops it');
      comeBack();
      await _wait(t, const Duration(seconds: 1));
      expect(fake.state.playing, isTrue);
    });

    testWidgets('a film a call paused stays so while the call goes on', (t) async {
      final fake = await _play(t, [film]);
      await _wait(t, const Duration(seconds: 2));
      AudioGuard.say('pause');
      leave();
      comeBack();
      await _wait(t, const Duration(seconds: 1));
      expect(fake.state.playing, isFalse);
      AudioGuard.say('play');
      await t.pump();
      expect(fake.state.playing, isTrue);
    });
  });

  testWidgets('a refusal in a combined list is asked of the account the stream is from', (t) async {
    final logins = <String>[];
    XtreamSource account(String user, {int inUse = 0}) => XtreamSource(
      server: 'http://panel.example',
      username: user,
      password: 'p',
      client: MockClient((r) async {
        logins.add(user);
        return http.Response(
          '{"user_info": {"auth": 1, "status": "Active", "max_connections": "1", "active_cons": "$inUse"}}',
          200,
        );
      }),
    );
    currentCatalog.value = Catalog(
      CombinedSource([(name: 'A', source: account('ann')), (name: 'B', source: account('bob', inUse: 1))]),
    );
    addTearDown(() => currentCatalog.value = null);
    await http.runWithClient(() async {
      await _play(t, [
        PlayItem(url: 'http://panel.example/movie/bob/p/5.mkv', title: 'A Film', ref: MediaRef.movie(_film)),
      ], player: FakePlayer(starts: (_) => false));
      await _wait(t, const Duration(seconds: 2));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50))); // the panel's answer read
      await t.pump();
    }, () => MockClient((_) async => http.Response('', 403)));
    expect(logins, ['bob']);
    expect(find.textContaining('All the connections'), findsOneWidget);
  });

  testWidgets('an episode pressed twice in Continue watching opens one player', (t) async {
    final engines = <FakeEngine>[];
    PlaybackEngine.fake = () {
      engines.add(_Engine(FakePlayer()));
      return engines.last;
    };
    addTearDown(() => PlaybackEngine.fake = null);
    final source = _SlowSource();
    late BuildContext home;
    await t.pumpWidget(
      SettingsScope(
        settings: _settings,
        child: MaterialApp(
          theme: buildTheme(),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => LibraryScope(library: _library, child: child!),
          home: Builder(
            builder: (context) {
              home = context;
              return const Scaffold();
            },
          ),
        ),
      ),
    );
    final [one, two] = [for (final e in episodes()) e.ref!];
    unawaited(playFromLibrary(home, source, one));
    await t.pump(const Duration(milliseconds: 1500));
    unawaited(playFromLibrary(home, source, one));
    await _wait(t, const Duration(seconds: 6));
    expect(source.asked, 1);
    expect(engines, hasLength(1));
    expect(find.byType(PlayerScreen, skipOffstage: false), findsOneWidget);

    // Another title meanwhile (or one sent from another device) takes its place
    Navigator.of(home).popUntil((r) => r.isFirst);
    await _wait(t, const Duration(seconds: 1));
    unawaited(playFromLibrary(home, source, one));
    await t.pump(const Duration(milliseconds: 1500));
    unawaited(playFromLibrary(home, source, two));
    await _wait(t, const Duration(seconds: 6));
    expect(engines, hasLength(2));
    expect((engines.last.player as FakePlayer).opened.single.uri, 'http://x/series/e2.mkv');
    await t.pumpWidget(const SizedBox());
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
