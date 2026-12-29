// Multiview with players of the tests' own: channels that drop, that the provider refuses, the app
// left and come back to, the sound another app takes, and a profile's time running out.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/data/models.dart';
import 'package:iptv_player/data/profiles.dart';
import 'package:iptv_player/data/settings.dart';
import 'package:iptv_player/l10n/app_localizations.dart';
import 'package:iptv_player/player/audio_guard.dart';
import 'package:iptv_player/player/multiview_screen.dart';
import 'package:iptv_player/player/play.dart';
import 'package:iptv_player/ui/theme.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_player.dart';

/// A tile's player: what is asked of it is kept in [log], with the others', and it stops as
/// media_kit's does, back to nothing.
class _TilePlayer extends FakePlayer {
  _TilePlayer(this.log, this.name, {required super.starts, this.stopping});

  final List<String> log;
  final String name;
  final Future<void>? stopping; // how long the provider's connection takes to close
  double? volume;

  @override
  Future<void> open(Playable playable, {bool play = true}) {
    log.add('$name open ${Uri.parse((playable as Media).uri).pathSegments.last}');
    return super.open(playable, play: play);
  }

  @override
  Future<void> stop() async {
    state = const PlayerState();
    await stopping;
    log.add('$name stopped');
  }

  @override
  Future<void> setVolume(double volume) async => this.volume = volume;

  /// Plays for [seconds], its time moving on from [from].
  Future<void> plays(WidgetTester t, int seconds, {Duration from = Duration.zero}) async {
    for (var i = 1; i <= seconds; i++) {
      if (state.playing) moveTo(from + Duration(seconds: i));
      await t.pump(const Duration(seconds: 1));
    }
  }
}

class _Engine extends FakeEngine {
  _Engine(super.player);

  @override
  Future<void> dispose() async {}
}

PlayItem _channel(int i) => PlayItem(
  url: 'http://panel/$i',
  title: 'Channel $i',
  ref: MediaRef.channel(LiveChannel(id: '$i', name: 'Channel $i')),
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final l = lookupAppLocalizations(const Locale('en'));
  late AppSettings settings;
  late Library library;
  late List<_TilePlayer> players;
  late List<String> log;
  late bool Function(String url) starts;
  Future<void>? stopping;

  setUp(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform_views, (_) async => null);
    SharedPreferences.setMockInitialValues({'player.volume': 20.0});
    settings = await AppSettings.load();
    library = await Library.load('test', mainProfileId);
    await ProfileStore.instance.load();
    players = [];
    log = [];
    starts = (_) => true;
    stopping = null;
  });

  Future<void> show(WidgetTester t) async {
    final navigator = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      SettingsScope(
        settings: settings,
        child: LibraryScope(
          library: library,
          child: MaterialApp(
            navigatorKey: navigator,
            theme: buildTheme(),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: Text('home')),
          ),
        ),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => MultiviewScreen(
            first: _channel(1),
            channels: [for (var i = 1; i <= 3; i++) _channel(i)],
            startEngine: (_) async {
              final p = _TilePlayer(log, 'p${players.length + 1}', starts: (u) => starts(u), stopping: stopping);
              players.add(p);
              return _Engine(p);
            },
            playFull: (context, items, {index = 0, replace = false}) async {
              log.add('full ${items[index].title}');
              unawaited(
                Navigator.of(context)
                    .pushReplacement(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('the player')))),
              );
            },
          ),
        ),
      ),
    );
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
  }

  /// Everything closed, and what still waited has run.
  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 30));
  }

  Future<void> pick(WidgetTester t, String button, String channel) async {
    await t.tap(find.text(button));
    await t.pump(const Duration(milliseconds: 500));
    await t.tap(find.text(channel).last);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
  }

  void go(List<AppLifecycleState> through) => through.forEach(binding.handleAppLifecycleStateChanged);
  void leave() => go([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
  void comeBack() => go([AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);

  testWidgets('nothing opens again while the app is away, and each channel does on coming back', (t) async {
    await show(t);
    final p = players.single;
    await p.plays(t, 5);
    leave();
    await t.pump(const Duration(seconds: 60));
    expect(log, ['p1 open 1', 'p1 stopped']);
    comeBack();
    await t.pump(const Duration(seconds: 1));
    expect(log, ['p1 open 1', 'p1 stopped', 'p1 open 1']);
    await close(t);
  });

  testWidgets('a reopen that waited does not come while the app is away', (t) async {
    await show(t);
    players.single.end();
    await t.pump(const Duration(milliseconds: 100));
    leave();
    await t.pump(const Duration(seconds: 60));
    expect(players.single.opened, hasLength(1));
    comeBack();
    await close(t);
  });

  testWidgets('a window that only lost the focus goes on as it was', (t) async {
    await show(t);
    go([AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await players.single.plays(t, 3);
    expect(players.single.opened, hasLength(1));
    await close(t);
  });

  testWidgets('a channel whose time starts again is not taken for a frozen one', (t) async {
    await show(t);
    final p = players.single;
    await p.plays(t, 3, from: const Duration(hours: 1));
    await p.plays(t, 30);
    expect(p.opened, hasLength(1));
    // One that does freeze is opened again
    await t.pump(const Duration(seconds: 16));
    expect(p.opened, hasLength(2));
    await close(t);
  });

  testWidgets('changing a channel: the old one is let go before the new one is asked for', (t) async {
    final closed = Completer<void>();
    stopping = closed.future;
    await show(t);
    await pick(t, l.multiviewChange, 'Channel 2');
    expect(log, ['p1 open 1']);
    closed.complete();
    await t.pump(const Duration(milliseconds: 100));
    expect(log, ['p1 open 1', 'p1 stopped', 'p2 open 2']);
    await close(t);
  });

  testWidgets('changing a channel does not wait for good for a player that is stuck', (t) async {
    stopping = Completer<void>().future;
    await show(t);
    await pick(t, l.multiviewChange, 'Channel 2');
    await t.pump(const Duration(seconds: 2));
    expect(log, ['p1 open 1', 'p2 open 2']);
    await close(t);
  });

  testWidgets('a channel refused is asked for once more before it is unavailable', (t) async {
    starts = (_) => false;
    await show(t);
    expect(players.single.opened, hasLength(1));
    expect(find.text(l.channelUnavailable), findsNothing);
    await t.pump(const Duration(milliseconds: 1500));
    await t.pump(const Duration(milliseconds: 100));
    expect(players.single.opened, hasLength(2));
    expect(find.text(l.channelUnavailable), findsOneWidget);
    await t.pump(const Duration(seconds: 60));
    expect(players.single.opened, hasLength(2));
    await close(t);
  });

  testWidgets('a channel that dropped has all its tries, and a tap gives it new ones', (t) async {
    await show(t);
    final p = players.single;
    await p.plays(t, 5);
    starts = (_) => false;
    p.end();
    await t.pump(const Duration(milliseconds: 100));
    for (final (i, wait) in [1, 2, 4, 8, 16].indexed) {
      expect(find.text(l.channelUnavailable), findsNothing);
      expect(p.opened, hasLength(i + 1));
      await t.pump(Duration(seconds: wait));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(p.opened, hasLength(6));
    expect(find.text(l.channelUnavailable), findsOneWidget);

    starts = (_) => true;
    await t.tap(find.text(l.channelUnavailable));
    await p.plays(t, 3);
    expect(p.opened, hasLength(7));
    expect(find.text(l.channelUnavailable), findsNothing);
    await close(t);
  });

  testWidgets('a channel that is back within its tries plays on', (t) async {
    await show(t);
    final p = players.single;
    await p.plays(t, 5);
    starts = (_) => false;
    p.end();
    await t.pump(const Duration(seconds: 2));
    starts = (_) => true;
    await t.pump(const Duration(seconds: 3));
    await p.plays(t, 20);
    expect(p.opened, hasLength(3)); // the first, one refused, the one that plays
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await close(t);
  });

  testWidgets('given up after dropping again and again, a tap opens it', (t) async {
    await show(t);
    final p = players.single;
    for (var i = 0; i < 6; i++) {
      p.end();
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(seconds: 17));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(l.channelUnavailable), findsOneWidget);
    final before = p.opened.length;
    await t.tap(find.text(l.channelUnavailable));
    await p.plays(t, 5);
    expect(p.opened, hasLength(before + 1));
    expect(find.text(l.channelUnavailable), findsNothing);
    await close(t);
  });

  testWidgets('the channel heard has the volume the player was left at', (t) async {
    await show(t);
    expect(players.single.volume, 20);
    await pick(t, l.multiviewAdd, 'Channel 2');
    expect([for (final p in players) p.volume], [20, 0]);
    await close(t);
  });

  testWidgets('silent while a call has the sound, and once headphones come out until a channel is chosen', (t) async {
    await show(t);
    final p = players.single;
    expect(AudioGuard.say('pause'), isTrue);
    await t.pump();
    expect(p.volume, 0);
    expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);
    AudioGuard.say('play');
    await t.pump();
    expect(p.volume, 20);

    AudioGuard.say('lost');
    AudioGuard.say('play'); // not a call that ended: nothing comes back aloud by itself
    await t.pump();
    expect(p.volume, 0);
    await t.tap(find.text('Channel 1'));
    await t.pump();
    expect(p.volume, 20);
    expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
    await close(t);
    expect(AudioGuard.say('pause'), isFalse, reason: 'let go on leaving');
  });

  testWidgets("a profile's time running out with the picker open leaves no Multiview behind", (t) async {
    final store = ProfileStore.instance;
    final kid = await store.add('Kid', kids: true);
    await store.update(kid.copyWith(dailyMinutes: 1));
    await store.select(kid.id);
    addTearDown(() => store.select(mainProfileId));
    await show(t);
    final p = players.single;
    await p.plays(t, 50);
    await t.tap(find.text(l.multiviewAdd));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byType(Dialog), findsOneWidget);
    await p.plays(t, 15, from: const Duration(seconds: 50));
    await t.pump(const Duration(seconds: 1));
    expect(log.last, 'full Channel 1');
    expect(find.text('the player'), findsOneWidget);
    expect(find.byType(Dialog, skipOffstage: false), findsNothing);
    expect(find.byType(MultiviewScreen, skipOffstage: false), findsNothing);
    await close(t);
  });

  testWidgets('left while its channels are let go: the screen it came from stays, with no player over it', (t) async {
    final closed = Completer<void>();
    stopping = closed.future;
    await show(t);
    await t.tap(find.text(l.multiviewFull));
    await t.pump();
    t.state<NavigatorState>(find.byType(Navigator)).pop();
    await t.pump(const Duration(milliseconds: 50)); // on its way out, still on screen
    expect(find.byType(MultiviewScreen), findsOneWidget);
    closed.complete();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('home'), findsOneWidget);
    expect(log, ['p1 open 1', 'p1 stopped']);
    await close(t);
  });
}
