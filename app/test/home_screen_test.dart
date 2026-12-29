// The open playlist's shell with a TV's remote: where the focus goes between the side menu and the
// tabs, what the tabs show as the library, the lists and the profile change, and what is asked of the
// provider meanwhile.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/chromecast/cast_discovery.dart';
import 'package:iptv_player/chromecast/cast_plan.dart';
import 'package:iptv_player/chromecast/cast_session.dart';
import 'package:iptv_player/chromecast/chromecast_service.dart';
import 'package:iptv_player/data/catalog.dart';
import 'package:iptv_player/data/epg.dart';
import 'package:iptv_player/data/kids.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/data/models.dart';
import 'package:iptv_player/data/playlists.dart';
import 'package:iptv_player/data/profiles.dart';
import 'package:iptv_player/data/settings.dart';
import 'package:iptv_player/data/source.dart';
import 'package:iptv_player/device.dart';
import 'package:iptv_player/l10n/app_localizations.dart';
import 'package:iptv_player/player/play.dart';
import 'package:iptv_player/remote/remote_input.dart';
import 'package:iptv_player/sync/cast.dart';
import 'package:iptv_player/ui/cast_screen.dart';
import 'package:iptv_player/ui/common.dart';
import 'package:iptv_player/ui/guide_screen.dart';
import 'package:iptv_player/ui/home_screen.dart';
import 'package:iptv_player/ui/profiles_screen.dart';
import 'package:iptv_player/ui/remote_keys.dart';
import 'package:iptv_player/ui/search_tab.dart';
import 'package:iptv_player/ui/title_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Source implements ContentSource, KidsFilter {
  _Source({this.categories = 2, this.withSeries = false});

  final int categories;
  final bool withSeries;
  var failMovies = 0, failSeries = 0, moviesAsked = 0; // times
  var shortAsked = 0;
  Completer<void>? listsWait, categoriesWait;
  Future<EpgGuide> Function()? guideFrom;

  @override
  Future<List<Category>> liveCategories() async {
    await categoriesWait?.future;
    return [for (var i = 0; i < categories; i++) Category(id: '$i', name: 'Cat $i')];
  }

  @override
  Future<List<LiveChannel>> liveChannels([String? c]) async => [
    for (var i = 0; i < 3; i++) LiveChannel(id: 'c$c-$i', name: 'Channel $c-$i', number: 700 + i, epgId: 'e$c-$i'),
  ];

  @override
  Future<List<Category>> movieCategories() async => const [Category(id: 'm', name: 'Films')];

  @override
  Future<List<Movie>> movies([String? c]) async {
    if (c == null) {
      moviesAsked++;
      await listsWait?.future;
      if (failMovies > 0) {
        failMovies--;
        throw const SourceException(SourceError.providerBusy);
      }
    }
    return const [
      Movie(id: '5', name: 'Zorro', year: 2024, rating: 7.5, poster: 'http://x/p.jpg', plot: 'p', genre: 'Adventure'),
    ];
  }

  @override
  Future<List<Category>> seriesCategories() async => const [];

  @override
  Future<List<Series>> series([String? c]) async {
    if (failSeries > 0) {
      failSeries--;
      throw const SourceException(SourceError.providerBusy);
    }
    return withSeries
        ? [
            const Series(id: 'up', name: 'Upnexter'),
            Series(id: 'nw', name: 'Newepper', updated: DateTime.now().add(const Duration(days: 1))),
          ]
        : const [];
  }

  @override
  Future<SeriesDetail> seriesDetail(Series s) async => SeriesDetail(
    series: s,
    seasons: {
      1: [for (var i = 1; i < 6; i++) Episode(id: '${s.id}$i', season: 1, number: i, title: 'E$i')],
    },
  );

  @override
  Future<List<EpgEntry>> shortEpg(LiveChannel c, {int limit = 4}) async {
    shortAsked++;
    return const [];
  }

  @override
  Future<EpgGuide> guide() async => guideFrom == null ? EpgGuide(const {}) : await guideFrom!();

  @override
  String liveUrl(LiveChannel c) => 'http://x/live/${c.id}.ts';

  @override
  String movieUrl(Movie m) => throw const SourceException(SourceError.unreachable); // no player in a test

  @override
  Map<String, String> headersFor(String url) => const {};

  @override
  bool hideAdult = false, kidsOnly = false;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _CastSession implements CastSession {
  @override
  final status = ValueNotifier(const CastStatus(phase: CastPhase.playing));

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Cast implements ChromecastCast {
  @override
  final device = ChromecastDevice(id: 'tv', name: 'Living room', host: '127.0.0.1');
  @override
  final item = const PlayItem(url: 'http://x/movie/5.mp4', title: 'Zorro');
  @override
  final session = _CastSession();
  @override
  ValueListenable<CastStatus> get status => session.status;
  @override
  final plan = const CastPlan([]);
  @override
  CastTrouble? get trouble => null;
  @override
  bool get isOfOpenLibrary => true;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _playlist = Playlist(id: 'p', name: 'My provider', type: PlaylistType.xtream, url: 'http://x', username: 'u');

late AppSettings settings;
late Library library;
var _tab = 0;

/// The app as on a TV, with its remote's keys.
Widget _app(Widget home) => SettingsScope(
  settings: settings,
  child: MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (_, child) => LibraryScope(
      library: library,
      child: Shortcuts(
        shortcuts: tvShortcuts,
        child: Actions(actions: {DirectionalFocusIntent: ScrollWhenStuckAction()}, child: child!),
      ),
    ),
    home: home,
  ),
);

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _press(WidgetTester t, LogicalKeyboardKey k) async {
  await t.sendKeyEvent(k);
  await _settle(t);
}

String? get _on => FocusManager.instance.primaryFocus?.debugLabel;

FocusNode _node(String label) => FocusManager.instance.rootScope.descendants.firstWhere((n) => n.debugLabel == label);

/// To tab [i] through the side menu.
Future<void> _go(WidgetTester t, int i) async {
  _node('nav $_tab').requestFocus();
  await t.pump();
  while (_tab != i) {
    await t.sendKeyEvent(i > _tab ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.arrowUp);
    await t.pump();
    _tab += i > _tab ? 1 : -1;
  }
  expect(_on, 'nav $i');
  await _press(t, LogicalKeyboardKey.enter);
}

Future<void> _open(WidgetTester t, _Source source, {Playlist playlist = _playlist, Size? size}) async {
  t.view.physicalSize = size ?? const Size(1920, 1080);
  t.view.devicePixelRatio = 2;
  addTearDown(t.view.reset);
  await t.pumpWidget(_app(HomeScreen(playlist: playlist, source: source)));
  await _settle(t);
}

/// Real connections, but to this machine alone: a poster's made-up host fails at once, rather than
/// when the network says there is none, which may be after the test.
class _LoopbackOnly extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => super.createHttpClient(context)
    ..connectionFactory = (url, _, _) => url.host == '127.0.0.1'
        ? Socket.startConnect(url.host, url.port)
        : throw SocketException('Not this machine: ${url.host}');
}

Finder _in(Type tab, String text) => find.descendant(of: find.byType(tab), matching: find.text(text));

void main() {
  setUp(() async {
    _tab = 0;
    SharedPreferences.setMockInitialValues({});
    settings = await AppSettings.load();
    library = await Library.load('p', mainProfileId);
    await ProfileStore.instance.load();
    isTv = true;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  });
  tearDown(() {
    isTv = false;
    castRequest.value = null;
    reopenAfterProfile.value = null;
    ChromecastService.instance.current.value = null;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  group('the remote', () {
    testWidgets('on a tab with nothing in it stays in the side menu, and goes on from there', (t) async {
      await _open(t, _Source());
      await _go(t, 2);
      expect(find.text('This playlist has no series.'), findsOneWidget);
      expect(_on, 'nav 2');
      await _press(t, LogicalKeyboardKey.arrowRight);
      expect(_on, 'nav 2', reason: 'there is nothing to go to');
      await _press(t, LogicalKeyboardKey.arrowUp);
      expect(_on, 'nav 1');
    });

    testWidgets('left on nothing in a tab gets to the side menu with Left', (t) async {
      await _open(t, _Source());
      await _go(t, 2);
      _node('tab 2').requestFocus(); // as when what it was on goes
      await t.pump();
      expect(_on, 'tab 2');
      await _press(t, LogicalKeyboardKey.arrowLeft);
      expect(_on, 'nav 2');
    });

    testWidgets('waits in the side menu for a tab still loading, whose content then takes it', (t) async {
      final source = _Source();
      await _open(t, source);
      await _go(t, 1);
      expect(FocusManager.instance.primaryFocus!.context!.findAncestorWidgetOfExactType<PrimaryButton>(), isNotNull);
    });

    testWidgets('gone on along the side menu meanwhile, it stays there as the tab comes in', (t) async {
      final source = _Source()..categoriesWait = Completer();
      await _open(t, source);
      await _go(t, 3);
      expect(_on, 'nav 3');
      await _press(t, LogicalKeyboardKey.arrowDown);
      expect(_on, 'nav 4');
      source.categoriesWait!.complete();
      await _settle(t);
      expect(find.text('Cat 1'), findsOneWidget);
      expect(_on, 'nav 4');
      await _press(t, LogicalKeyboardKey.arrowRight);
      expect(_node('tab 3').hasFocus, isTrue, reason: 'into the tab on screen all the same');
      expect(_on, isNot('tab 3'), reason: 'on something');
    });

    testWidgets('back from the cast opened in the side menu is on the cast again', (t) async {
      ChromecastService.instance.current.value = _Cast();
      await _open(t, _Source());
      _node('nav 0').requestFocus();
      await t.pump();
      _node('Cast').requestFocus();
      await _settle(t);
      await _press(t, LogicalKeyboardKey.enter);
      expect(find.byType(CastScreen), findsOneWidget);
      t.state<NavigatorState>(find.byType(Navigator).first).pop();
      await _settle(t);
      expect(_on, 'Cast');
    });

    testWidgets('goes left from the channels to their category, far down the list too', (t) async {
      settings.keepLiveCategory('p', library.profileId, '60');
      await _open(t, _Source(categories: 100));
      await _go(t, 3);
      expect(find.text('Channel 60-0'), findsOneWidget);
      expect(find.text('Cat 60').hitTestable(), findsOneWidget, reason: 'Live TV opens with it in view');
      expect(_on, isNot('category 60'));
      await _press(t, LogicalKeyboardKey.arrowLeft);
      expect(_on, 'category 60');
      // And with the list scrolled away from it since
      final list = t.widget<ListView>(find.ancestor(of: find.text('Cat 60'), matching: find.byType(ListView)).first);
      _node('category 60').context!; // built
      await _press(t, LogicalKeyboardKey.arrowRight);
      expect(_on, isNot('category 60'));
      list.controller!.jumpTo(0);
      await _settle(t);
      expect(find.text('Cat 60'), findsNothing);
      await _press(t, LogicalKeyboardKey.arrowLeft);
      expect(_on, 'category 60');
      expect(find.text('Cat 60').hitTestable(), findsOneWidget);
    });

    /// Home on an M3U served here, and what updates its lists.
    Future<Future<void> Function()> onM3u(WidgetTester t) async {
      final real = HttpOverrides.current;
      HttpOverrides.global = _LoopbackOnly();
      addTearDown(() => HttpOverrides.global = real);
      final folder = Directory.systemTemp.createTempSync('home_screen');
      addTearDown(() => folder.deleteSync(recursive: true));
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => folder.path,
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        ),
      );
      final server = (await t.runAsync(() => HttpServer.bind(InternetAddress.loopbackIPv4, 0)))!;
      server.listen((r) async {
        r.response.write(
          '#EXTM3U\n#EXTINF:-1 group-title="News",One\nhttp://127.0.0.1:1/one.ts\n'
          '#EXTINF:-1 group-title="Films",A Film (2020)\nhttp://127.0.0.1:1/film.mp4\n',
        );
        await r.response.close();
      });
      addTearDown(() => server.close(force: true));
      await _open(
        t,
        _Source(),
        playlist: Playlist(id: 'p', name: 'L', type: PlaylistType.m3u, url: 'http://127.0.0.1:${server.port}/a.m3u'),
      );
      return () async {
        Object? ended;
        await t.runAsync(() async {
          unawaited(openPlaylist.value!.refresh().then<void>((v) => ended = v, onError: (Object e) => ended = e));
          for (var i = 0; i < 100 && ended == null; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            await t.pump(const Duration(milliseconds: 100));
          }
        });
        expect(ended, isA<({int movies, int series, int channels})>());
        await _settle(t);
      };
    }

    testWidgets('stays in the side menu as the lists are updated, and in the tab goes to its start', (t) async {
      final update = await onM3u(t);
      _node('nav 3').requestFocus();
      await _settle(t);
      _node('Settings').requestFocus();
      await _settle(t);
      await update();
      expect(_on, 'Settings');
      _node('nav 0').requestFocus();
      await t.pump();
      await _press(t, LogicalKeyboardKey.arrowRight);
      final before = FocusManager.instance.primaryFocus!;
      expect(_on, isNot(startsWith('nav')));
      await update();
      expect(FocusManager.instance.primaryFocus, isNot(before));
      expect(_node('tab 0').hasFocus, isTrue);
      expect(_on, isNot('tab 0'), reason: 'on something');
    });

    testWidgets('and what is typed in Search is still there, searched in the new lists', (t) async {
      final update = await onM3u(t);
      await _go(t, 4);
      remoteSearch.send('a film');
      await _settle(t);
      final found = find.descendant(of: find.byType(SearchTab), matching: find.textContaining('A Film'));
      expect(found, findsNothing);
      await update();
      expect(_in(SearchTab, 'a film'), findsOneWidget, reason: 'the field');
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100))); // its index
      await _settle(t);
      expect(found, findsWidgets);
    });
  });

  // A TV stick has no room for two catalogs: the old one goes before the new one comes
  for (final (what, failing) in [
    ('the panel down', (String? _) => true),
    ('one list failing', (String? action) => action == 'get_vod_streams'),
  ]) {
    testWidgets('an update that fails on a low-memory device, $what, goes back to the lists on disk', (t) async {
      lowMemory = true;
      addTearDown(() => lowMemory = false);
      final real = HttpOverrides.current;
      HttpOverrides.global = _LoopbackOnly();
      addTearDown(() => HttpOverrides.global = real);
      final folder = Directory.systemTemp.createTempSync('home_screen');
      addTearDown(() async {
        // What the last source still writes there may hold a file a moment longer, on Windows
        for (var i = 0; folder.existsSync(); i++) {
          try {
            folder.deleteSync(recursive: true);
          } on FileSystemException {
            if (i > 40) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }
      });
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, (_) async => folder.path);
      addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(paths, null));
      var down = false;
      final server = (await t.runAsync(() => HttpServer.bind(InternetAddress.loopbackIPv4, 0)))!;
      server.listen((r) async {
        final action = r.uri.queryParameters['action'];
        if (down && failing(action)) {
          r.response.statusCode = 503;
        } else {
          r.response.write(switch (action) {
            null => '{"user_info":{"auth":1,"status":"Active"},"server_info":{"timezone":"UTC"}}',
            'get_live_categories' ||
            'get_vod_categories' ||
            'get_series_categories' => '[{"category_id":"1","category_name":"All"}]',
            'get_live_streams' => '[{"num":1,"name":"News","stream_id":"1","category_id":"1"}]',
            'get_vod_streams' => '[{"num":1,"name":"Zorro","stream_id":"5","category_id":"1"}]',
            'get_series' => '[{"num":1,"name":"Show","series_id":"7","category_id":"1"}]',
            _ => '[]',
          });
        }
        await r.response.close();
      });
      addTearDown(() => server.close(force: true));
      final playlist = Playlist(
        id: 'p',
        name: 'L',
        type: PlaylistType.xtream,
        url: 'http://127.0.0.1:${server.port}',
        username: 'u',
        password: 'p',
      );
      await _open(t, _Source(), playlist: playlist);

      Future<Object?> update() async {
        Object? ended;
        await t.runAsync(() async {
          unawaited(openPlaylist.value!.refresh().then<void>((v) => ended = v, onError: (Object e) => ended = e));
          for (var i = 0; i < 300 && ended == null; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            await t.pump(const Duration(milliseconds: 100));
          }
        });
        await _settle(t);
        return ended;
      }

      expect(await update(), isA<({int movies, int series, int channels})>(), reason: 'kept on disk from now on');
      final before = currentCatalog.value;
      down = true;
      expect(await update(), isA<SourceException>(), reason: 'said all the same');
      expect(currentCatalog.value, isNot(before));
      final data = currentCatalog.value!.loaded!;
      expect([for (final c in data.live) c.name], ['News']);
      expect([for (final m in data.movies) m.name], ['Zorro']);
      expect([for (final s in data.series) s.name], ['Show']);
      expect(openPlaylist.value!.updating.value, isFalse, reason: 'and it can be asked for again');
    });
  }

  group('Live TV', () {
    testWidgets('out of sight asks nothing of the provider', (t) async {
      final source = _Source();
      await _open(t, source);
      await _go(t, 3);
      await _go(t, 1);
      final before = source.shortAsked;
      expect(before, greaterThan(0));
      for (var i = 0; i < 35; i++) {
        await t.pump(const Duration(minutes: 1)); // past what an empty answer is kept
        await t.pump(const Duration(milliseconds: 200));
      }
      expect(source.shortAsked, before);
      await _go(t, 3);
      expect(source.shortAsked, greaterThan(before), reason: 'back in sight, it does');
    });

    MediaRef channel(int i) => MediaRef(kind: MediaKind.live, id: 'cnull-$i', title: 'Channel null-$i');

    testWidgets('on the favorites shows one added elsewhere, on coming back', (t) async {
      await library.toggleFavorite(channel(0));
      await _open(t, _Source());
      await _go(t, 3);
      expect(_in(LiveTab, 'Channel null-0'), findsOneWidget);
      await _go(t, 1);
      await library.toggleFavorite(channel(1));
      await _settle(t);
      await _go(t, 3);
      expect(_in(LiveTab, 'Channel null-1'), findsOneWidget);
      // Taken off with the group on screen, it does not go from under the remote
      await library.toggleFavorite(channel(1));
      await _settle(t);
      expect(_in(LiveTab, 'Channel null-1'), findsOneWidget);
    });

    testWidgets('the favorites get their number once the lists are in, the remote where it was', (t) async {
      final source = _Source()..listsWait = Completer();
      await library.toggleFavorite(channel(0));
      await library.toggleFavorite(channel(1));
      await _open(t, source);
      await _go(t, 3);
      expect(_in(LiveTab, '700'), findsNothing);
      final on = FocusManager.instance.primaryFocus;
      source.listsWait!.complete();
      await _settle(t);
      expect(_in(LiveTab, '700'), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, on);
    });
  });

  testWidgets('a guide asked for again comes in though the guide screen was left meanwhile', (t) async {
    final again = Completer<EpgGuide>();
    final source = _Source()..guideFrom = () async => throw const SourceException(SourceError.timeout);
    await _open(t, source);
    await _go(t, 3);
    await t.tap(find.byIcon(Icons.view_timeline_rounded));
    await _settle(t);
    source.guideFrom = () => again.future;
    await t.tap(find.text('Retry'));
    await _settle(t);
    expect(find.text('Retry'), findsNothing);
    t.state<NavigatorState>(find.byType(Navigator).first).pop();
    await _settle(t);
    expect(find.byType(GuideScreen), findsNothing);
    final guide = EpgGuide(const {});
    again.complete(guide);
    await _settle(t);
    expect(t.widget<LiveTab>(find.byType(LiveTab)).guide.value, same(guide));
  });

  group('the series on Home', () {
    Future<void> watched(String s, int n) => library.record(
      MediaRef(
        kind: MediaKind.episode,
        id: '$s$n',
        title: 'E$n',
        seriesId: s,
        seriesTitle: s == 'up' ? 'Upnexter' : 'Newepper',
        season: 1,
        number: n,
      ),
      position: const Duration(minutes: 40),
      duration: const Duration(minutes: 40),
    );

    Finder row(String title, String name) => find.descendant(
      of: find.ancestor(of: find.widgetWithText(SectionHeader, title), matching: find.byType(Column)).first,
      matching: find.textContaining(name),
    );

    testWidgets('are each in their own row once the lists are in', (t) async {
      await watched('up', 2);
      await watched('nw', 2);
      await library.toggleFavorite(const MediaRef(kind: MediaKind.movie, id: '5', title: 'Zorro'));
      await _open(t, _Source(withSeries: true), size: const Size(1920, 4000));
      expect(row('New episodes of your series', 'Newepper'), findsWidgets);
      expect(row('New episodes of your series', 'Upnexter'), findsNothing);
      expect(row('Up next', 'Upnexter'), findsWidgets);
    });

    testWidgets('come in with the list of series, one that failed at first', (t) async {
      await watched('up', 2);
      await _open(t, _Source(withSeries: true)..failSeries = 1, size: const Size(1920, 4000));
      expect(find.text('Up next'), findsNothing);
      await t.pump(Catalog.retryAfter);
      await _settle(t);
      expect(row('Up next', 'Upnexter'), findsWidgets);
    });

    testWidgets('go on to the next episode as one is watched', (t) async {
      await watched('up', 2);
      await _open(t, _Source(withSeries: true), size: const Size(1920, 4000));
      expect(row('Up next', 'E3'), findsOneWidget);
      await watched('up', 3);
      await _settle(t);
      expect(row('Up next', 'E3'), findsNothing);
      expect(row('Up next', 'E4'), findsOneWidget);
    });
  });

  testWidgets('a list that failed as the playlist opened comes in later, in every tab', (t) async {
    final source = _Source()..failMovies = 2;
    await _open(t, source);
    await _go(t, 1);
    expect(find.text('Adventure'), findsNothing);
    await _go(t, 4);
    remoteSearch.send('zorro');
    await _settle(t);
    expect(_in(SearchTab, 'Zorro'), findsNothing);
    final first = currentCatalog.value!.loaded;
    await t.pump(Catalog.retryAfter);
    await _settle(t);
    expect(source.moviesAsked, 2, reason: 'asked again by itself');
    expect(currentCatalog.value!.loaded, same(first), reason: 'still without it: nothing to draw anew');
    await t.pump(Catalog.retryAfter);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100))); // the search's index
    await _settle(t);
    expect(_in(SearchTab, 'Zorro'), findsWidgets);
    await _go(t, 1);
    expect(find.text('Adventure'), findsWidgets, reason: 'the genres of the Movies tab');
    await t.pump(Catalog.retryAfter * 3);
    expect(source.moviesAsked, 3, reason: 'and not asked for once it is in');
  });

  group('what another device sends to a playlist just opened for it', () {
    Future<void> send(WidgetTester t, _Source source, String id) async {
      castRequest.value = CastRequest(
        playlistId: 'p',
        ref: MediaRef(kind: MediaKind.movie, id: id, title: 'Film'),
        position: Duration.zero,
        from: 'Phone',
        at: DateTime.now(),
      );
      source
        ..hideAdult = true
        ..listsWait = Completer();
      await _open(t, source);
      expect(find.byType(SnackBar), findsNothing, reason: 'the lists are not in: nothing is known yet');
      source.listsWait!.complete();
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
    }

    testWidgets('plays in a kids profile that may see it', (t) async {
      await send(t, _Source()..kidsOnly = true, '5');
      expect(find.textContaining('Phone'), findsOneWidget);
      await _settle(t);
    });

    testWidgets('does not play where the lists leave it out', (t) async {
      await send(t, _Source(), 'adult');
      expect(find.textContaining('Phone'), findsNothing);
      expect(find.textContaining("isn't available"), findsOneWidget);
      await _settle(t);
    });
  });

  group('a profile made a kids one has its playlist opened again, once', () {
    final store = ProfileStore.instance;
    late String ana;
    late List<String> reopened;

    // As the playlists screen does
    void reopen() {
      final id = reopenAfterProfile.value;
      if (id == null || store.choosing) return;
      reopenAfterProfile.value = null;
      reopened.add(id);
    }

    Future<NavigatorState> open(WidgetTester t, {Profile Function(Profile)? as}) async {
      reopened = [];
      store.addListener(reopen);
      addTearDown(() => store.removeListener(reopen));
      await t.runAsync(() async {
        await store.setPin('1111');
        ana = (await store.add('Ana')).id;
        await store.update(store.profiles.firstWhere((p) => p.id == ana).copyWith(adult: true));
        await store.select(ana);
      });
      currentLibrary.value = Library.fromJson(const {}, playlistId: 'p', profileId: ana);
      addTearDown(() => currentLibrary.value = null);
      t.view.physicalSize = const Size(1920, 2160);
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      await t.pumpWidget(_app(const Scaffold(body: Text('playlists'))));
      final navigator = Navigator.of(t.element(find.text('playlists')));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => HomeScreen(playlist: _playlist, source: _Source(), profile: as?.call(store.current)),
          ),
        ),
      );
      await _settle(t);
      return navigator;
    }

    testWidgets('changed on another device', (t) async {
      await open(t);
      Future<void> merge(Profile p) async {
        await store.merge({
          'profiles': [p.copyWith(at: p.at + 1000).toJson()],
        });
        await _settle(t);
      }

      await merge(store.current.copyWith(name: 'Anna'));
      expect(find.byType(HomeScreen), findsOneWidget, reason: 'nothing that changes what it lists');
      await merge(store.current.copyWith(kids: true, adult: false));
      expect(find.byType(HomeScreen), findsNothing);
      expect(reopened, ['p']);
      expect(store.current.id, ana);
    });

    testWidgets('changed on another device while it was opening', (t) async {
      await open(t, as: (p) => p.copyWith(adult: false));
      expect(find.byType(HomeScreen), findsNothing);
      expect(reopened, ['p']);
    });

    testWidgets('changed here', (t) async {
      final navigator = await open(t);
      unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => EditProfileScreen(profile: store.current))));
      await _settle(t);
      await t.tap(find.text('Kids'));
      await _settle(t);
      await t.scrollUntilVisible(find.text('Save'), 200, scrollable: find.byType(Scrollable).last);
      await t.runAsync(() async => t.tap(find.text('Save')));
      await _settle(t);
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await _settle(t);
      expect(store.current.kids, isTrue);
      expect(find.text('playlists'), findsOneWidget, reason: 'all closed, but not what was under it');
      expect(find.byType(HomeScreen), findsNothing);
      expect(reopened, ['p']);
    });
  });
}
