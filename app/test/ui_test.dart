import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iptv_player/data/epg.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/data/models.dart';
import 'package:iptv_player/data/playlists.dart';
import 'package:iptv_player/data/profiles.dart';
import 'package:iptv_player/data/settings.dart';
import 'package:iptv_player/data/source.dart';
import 'package:iptv_player/data/xtream.dart';
import 'package:iptv_player/device.dart';
import 'package:iptv_player/l10n/app_localizations.dart';
import 'package:iptv_player/ui/account_screen.dart';
import 'package:iptv_player/ui/catalog.dart';
import 'package:iptv_player/ui/common.dart';
import 'package:iptv_player/ui/detail_screens.dart';
import 'package:iptv_player/ui/home_screen.dart';
import 'package:iptv_player/ui/playlists_screen.dart';
import 'package:iptv_player/ui/profiles_screen.dart';
import 'package:iptv_player/ui/remote_keys.dart';
import 'package:iptv_player/ui/remote_text_field.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeSource implements ContentSource {
  var failLive = false;

  @override
  Future<List<Category>> liveCategories() async => const [
    Category(id: '1', name: 'News'),
    Category(id: '2', name: 'Sports'),
  ];

  @override
  Future<List<LiveChannel>> liveChannels([String? categoryId]) async {
    if (failLive) throw const SourceException(SourceError.timeout);
    return [
      LiveChannel(
        id: '10',
        name: 'Channel $categoryId',
        number: 1,
        epgId: 'one.tv',
        archiveDays: categoryId == '1' ? 2 : 0,
      ),
    ];
  }

  @override
  Future<List<Category>> movieCategories() async => const [Category(id: 'm', name: '🎬 VOD | BLOCKBUSTERS')];

  @override
  Future<List<Movie>> movies([String? categoryId]) async => const [
    Movie(
      id: '5',
      name: 'A Film',
      year: 2024,
      rating: 7.5,
      poster: 'http://x/p.jpg',
      plot: 'A plot',
      genre: 'Action, Drama',
    ),
  ];

  @override
  Future<List<Category>> seriesCategories() async => const [];

  @override
  Future<List<Series>> series([String? categoryId]) async => const [];

  @override
  Future<SeriesDetail> seriesDetail(Series s) async => SeriesDetail(
    series: s,
    seasons: const {
      1: [Episode(id: 'e1', season: 1, number: 1, title: 'Pilot')],
      2: [Episode(id: 'e2', season: 2, number: 1, title: 'Return')],
    },
  );

  @override
  Future<List<EpgEntry>> shortEpg(LiveChannel c, {int limit = 4}) async => const [];

  @override
  Future<EpgGuide> guide() async => EpgGuide({
    'one.tv': [
      EpgEntry(
        title: 'Morning News',
        start: DateTime.now().subtract(const Duration(minutes: 30)),
        end: DateTime.now().add(const Duration(minutes: 30)),
      ),
    ],
  });

  @override
  String liveUrl(LiveChannel c) => 'http://x/live/${c.id}.ts';

  @override
  String movieUrl(Movie m) => 'http://x/movie/${m.id}.mkv';

  @override
  String episodeUrl(Episode e) => 'http://x/series/${e.id}.mkv';

  @override
  String? catchupUrl(LiveChannel c, DateTime start, Duration duration) => null;

  @override
  Map<String, String> headersFor(String url) => const {};

  @override
  bool hideAdult = false;
}

late AppSettings settings;
late Library library;

Widget app(Widget home, {Locale locale = const Locale('en')}) => SettingsScope(
  settings: settings,
  child: MaterialApp(
    builder: (_, child) => LibraryScope(library: library, child: child!),
    locale: locale,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  ),
);

/// The device's playlists: M3U lists named [ids], read anew.
Future<void> keepPlaylists(WidgetTester t, List<String> ids) async {
  FlutterSecureStorage.setMockInitialValues({});
  SharedPreferences.setMockInitialValues({
    'playlists': jsonEncode([
      for (final id in ids) {'id': id, 'name': id, 'type': 'm3u', 'url': 'http://lists.example/$id.m3u'},
    ]),
  });
  await t.runAsync(pumpEventQueue); // a screen shown before is done reading
  PlaylistStore.instance.reset();
  await t.runAsync(PlaylistStore.instance.load);
}

const playlist = Playlist(id: 'p', name: 'My provider', type: PlaylistType.xtream, url: 'http://x', username: 'u');

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    settings = await AppSettings.load();
    library = await Library.load('test', mainProfileId);
  });

  testWidgets('home tab starts empty and then shows "My list"', (t) async {
    await t.pumpWidget(app(HomeScreen(playlist: playlist, source: FakeSource())));
    await t.pumpAndSettle();
    expect(find.text('Make it yours'), findsOneWidget);
    final panel = find.ancestor(of: find.text('Make it yours'), matching: find.byType(Panel));
    expect(t.widget<CapyStatus>(find.descendant(of: panel, matching: find.byType(CapyStatus))).mood, CapyMood.empty);
    await library.toggleFavorite(const MediaRef(kind: MediaKind.movie, id: '5', title: 'A Film'));
    await t.pumpAndSettle();
    expect(find.text('Favorite movies'), findsOneWidget);
    expect(find.text('Make it yours'), findsNothing);
  });

  testWidgets('live tab opens on the first category and switches categories', (t) async {
    await t.pumpWidget(app(HomeScreen(playlist: playlist, source: FakeSource())));
    await t.pumpAndSettle();
    await t.tap(find.text('Live TV').first);
    await t.pumpAndSettle();
    expect(find.text('Channel 1'), findsOneWidget);
    expect(find.text('Morning News'), findsOneWidget); // what is on now, from the guide
    await t.tap(find.text('Sports'));
    await t.pumpAndSettle();
    expect(find.text('Channel 2'), findsOneWidget);
  });

  testWidgets('errors are shown translated, with retry', (t) async {
    final source = FakeSource()..failLive = true;
    await t.pumpWidget(
      app(
        HomeScreen(playlist: playlist, source: source),
        locale: const Locale('es'),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('TV').first);
    await t.pumpAndSettle();
    expect(find.text('El servidor no responde.'), findsOneWidget);
    source.failLive = false;
    await t.tap(find.text('Reintentar'));
    await t.pumpAndSettle();
    expect(find.text('Channel 1'), findsOneWidget);
  });

  testWidgets('movies tab: hero, genres, curated rows and clean provider categories', (t) async {
    await t.pumpWidget(app(HomeScreen(playlist: playlist, source: FakeSource())));
    await t.pumpAndSettle();
    await t.tap(find.text('Movies').first);
    await t.pumpAndSettle();
    expect(find.text('MOVIES'), findsOneWidget); // hero label
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Recently added'), findsOneWidget);
    // The rows further down are built as they come into sight
    final list = find
        .descendant(
          of: find.byType(CatalogTab),
          matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
        )
        .first;
    await t.scrollUntilVisible(find.text('Top rated'), 300, scrollable: list);
    expect(find.text('Top rated'), findsOneWidget);
    // The provider category, further down and with a readable name
    await t.scrollUntilVisible(find.text('Blockbusters'), 300, scrollable: list);
    // A genre chip, back up, opens every title of that genre
    final chips = find.descendant(of: find.byType(Focusable), matching: find.text('Action'));
    await t.scrollUntilVisible(chips, -300, scrollable: list);
    final chip = chips.first;
    await t.ensureVisible(chip);
    await t.pumpAndSettle();
    await t.tap(chip);
    await t.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Action'), findsOneWidget);
  });

  test('a card reads the movie or series it is of', () {
    const m = Movie(
      id: '5',
      name: 'A Film',
      year: 2024,
      rating: 7.5,
      poster: 'p',
      backdrop: 'b',
      plot: 'A plot',
      genre: 'Action, Drama',
    );
    final card = CatalogItem.movie(FakeSource(), m);
    expect(
      (card.id, card.title, card.poster, card.backdrop, card.rating, card.year, card.plot, card.note),
      ('movie:5', 'A Film', 'p', 'b', 7.5, 2024, 'A plot', null),
    );
    expect(card.genres, ['Action', 'Drama']);
    expect((card.play != null, card.trailer != null), (true, true));
    expect(card.loadBackdrop, isNull, reason: 'a source without full records');
    final xtream = XtreamSource(server: 'http://x', username: 'u', password: 'p');
    expect(CatalogItem.movie(xtream, m).loadBackdrop, isNotNull);

    const s = Series(
      id: 's',
      name: 'Show',
      cover: 'c',
      backdrop: 'b',
      plot: 'p',
      rating: 8,
      year: 2020,
      genre: 'Drama',
    );
    final show = CatalogItem.series(FakeSource(), s);
    expect(
      (show.id, show.title, show.poster, show.backdrop, show.plot, show.rating, show.year, show.note),
      ('series:s', 'Show', 'c', 'b', 'p', 8.0, 2020, null),
    );
    expect(show.genres, ['Drama']);
    expect((show.play, show.loadBackdrop, show.trailer != null), (null, null, true));

    final noted = card.withNote('Why');
    expect(
      (noted.id, noted.title, noted.poster, noted.note, noted.play != null),
      ('movie:5', 'A Film', 'p', 'Why', true),
    );
    expect(noted.genres, ['Action', 'Drama']);
    final plain = CatalogItem(id: 'x', title: 'X', open: (_) {});
    expect(plain.genres, isEmpty);
    expect((plain.play, plain.trailer, plain.loadBackdrop, plain.note), (null, null, null, null));
  });

  testWidgets("a card opens its movie's page", (t) async {
    final card = CatalogItem.movie(FakeSource(), const Movie(id: '5', name: 'A Film', year: 2024));
    await t.pumpWidget(
      app(
        Builder(
          builder: (c) => TextButton(onPressed: () => card.open(c), child: const Text('open')),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byType(MovieDetailScreen), findsOneWidget);
    expect(find.text('A Film'), findsWidgets);
  });

  testWidgets('a movie page lists its versions, numbered when two read the same', (t) async {
    const versions = [
      Movie(id: '1', name: 'Heat', year: 1995, categoryId: 'm', extension: 'mkv'),
      Movie(id: '2', name: 'Heat', year: 1995, categoryId: 'm', extension: 'mkv'),
      Movie(id: '3', name: 'Heat', year: 1995, categoryId: 'm', extension: 'mp4'),
    ];
    await t.pumpWidget(app(MovieDetailScreen(source: FakeSource(), movie: versions[1], versions: versions)));
    await t.pumpAndSettle();
    final page = find.byType(Scrollable).first;
    await t.scrollUntilVisible(find.text('Blockbusters · MP4'), 300, scrollable: page);
    expect(find.text('Blockbusters · MKV · 1'), findsOneWidget);
    expect(find.text('Blockbusters · MKV · 2'), findsOneWidget);
  });

  testWidgets('series page lists episodes per season', (t) async {
    await t.pumpWidget(
      app(
        SeriesDetailScreen(
          source: FakeSource(),
          series: const Series(id: 's', name: 'Show'),
        ),
      ),
    );
    await t.pumpAndSettle();
    final page = find.byType(Scrollable).first;
    await t.scrollUntilVisible(find.text('1. Pilot'), 300, scrollable: page);
    await t.tap(find.text('Season 2'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('1. Return'), 300, scrollable: page);
    expect(find.text('2 seasons'), findsOneWidget);
  });

  testWidgets('on a short screen the menu keeps to its icons, and opens for a remote', (t) async {
    // A phone in landscape, or a TV at 1080p (540 points high)
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(app(HomeScreen(playlist: playlist, source: FakeSource())));
    await t.pumpAndSettle();
    // Icons only: the names are for a long press and screen readers
    expect(find.byTooltip('Movies'), findsOneWidget);
    expect(find.text('Settings'), findsNothing);
    expect(find.bySemanticsLabel('Series'), findsWidgets);
    // A remote going left from the content opens it, names and all, on the current section
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    // Back to the content, it closes
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(find.text('Settings'), findsNothing);
    // A touch on an icon goes there without opening it
    await t.tap(find.byTooltip('Live TV'));
    await t.pumpAndSettle();
    expect(find.text('Sports'), findsWidgets);
    expect(find.text('Settings'), findsNothing);
  });

  testWidgets('on a TV the menu keeps its names under the icons, all of it in sight, and never opens', (t) async {
    // A TV at 1080p: 540 points high
    isTv = true;
    addTearDown(() => isTv = false);
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    await t.pumpWidget(app(HomeScreen(playlist: playlist, source: FakeSource())));
    await t.pumpAndSettle();
    final settings = t.getRect(find.text('Settings'));
    expect(settings.bottom, lessThanOrEqualTo(540), reason: 'the last item fits, with the bigger logo');
    expect(find.text('Movies'), findsWidgets);
    final rail = t.getRect(find.text('Settings')).left;
    // A remote going left onto the menu: it stays as it is
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pumpAndSettle();
    expect(t.getRect(find.text('Settings')).left, rail, reason: 'not opened over the content');
    expect(t.getRect(find.text('Settings')).bottom, settings.bottom);
  });

  testWidgets('on a TV, Settings starts on the account, in sight, and Up comes back to it', (t) async {
    isTv = true;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() {
      isTv = false;
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
    });
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    final account = AccountInfo(
      status: 'Active',
      expires: DateTime(2030),
      maxConnections: 2,
      activeConnections: 0,
      formats: const ['ts', 'm3u8'],
      serverTimezone: 'Europe/Madrid',
    );
    await t.pumpWidget(
      app(
        Shortcuts(
          shortcuts: tvShortcuts,
          child: Actions(
            actions: {DirectionalFocusIntent: ScrollWhenStuckAction()},
            child: AccountScreen(playlist: playlist, account: account, onSwitchPlaylist: () {}),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final status = find.text('Status');
    bool focused() => status.evaluate().isNotEmpty && Focus.of(t.element(status)).hasPrimaryFocus;
    expect(focused(), isTrue);
    expect(status.hitTestable(), findsOneWidget);

    for (var i = 0; i < 6; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
    }
    expect(focused(), isFalse);
    expect(status.hitTestable(), findsNothing, reason: 'down the settings');
    for (var i = 0; i < 6; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
    }
    expect(focused(), isTrue);
    expect(status.hitTestable(), findsOneWidget);
  });

  testWidgets('in Spanish, a setting that is off says "No", not the word for subtitles', (t) async {
    t.view.physicalSize = const Size(800, 3000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await settings.set(screensaverMinutes: 0);
    await t.pumpWidget(
      app(
        AccountScreen(playlist: playlist, onSwitchPlaylist: () {}),
        locale: const Locale('es'),
      ),
    );
    await t.pumpAndSettle();
    final saver = find.ancestor(of: find.text('Protector de pantalla'), matching: find.byType(Focusable));
    expect(find.descendant(of: saver, matching: find.text('No')), findsOneWidget);
    expect(find.text('Desactivados'), findsNothing);
  });

  testWidgets('a kids profile with no PIN is not offered to add playlists, but for the first one', (t) async {
    final store = ProfileStore.instance;
    await t.runAsync(() async {
      await store.load();
      await store.select((await store.add('Leo', kids: true)).id);
    });
    await keepPlaylists(t, const []);
    addTearDown(() async {
      SharedPreferences.setMockInitialValues({});
      await store.load();
    });
    expect(adultActionsHidden, isTrue);
    await t.pumpWidget(app(const PlaylistsScreen()));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Add playlist'), findsOneWidget, reason: 'a new device has to start somewhere');

    // Two, so that neither opens by itself
    await t.pumpWidget(const SizedBox());
    await keepPlaylists(t, ['a', 'b']);
    await t.pumpWidget(app(const PlaylistsScreen()));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('a'), findsOneWidget);
    expect(find.text('Add playlist'), findsNothing);
    expect(find.text('Use your phone'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a provider's link saved as an M3U list keeps the guide's time and what it does not know", (t) async {
    t.view.physicalSize = const Size(800, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Playlist? saved;
    await t.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async => saved = await Navigator.of(context).push<Playlist>(
              MaterialPageRoute(
                builder: (_) => const AddPlaylistScreen(
                  initial: Playlist(
                    id: 'p',
                    name: 'Mine',
                    type: PlaylistType.m3u,
                    url: 'http://old.example/list.m3u',
                    guideShift: 120,
                    extra: {'later': 1},
                  ),
                ),
              ),
            ),
            child: const Text('Edit'),
          ),
        ),
      ),
    );
    await t.tap(find.text('Edit'));
    await t.pumpAndSettle();
    const link = 'http://tv.example/get.php?username=ana&password=secret&type=m3u_plus';
    await t.enterText(find.widgetWithText(RemoteTextFormField, 'http://old.example/list.m3u'), link);
    await t.pumpAndSettle();
    // The panel's API is closed; the list itself comes
    final client = MockClient(
      (req) async => req.url.path == '/get.php'
          ? http.Response('#EXTM3U\n#EXTINF:-1,One\nhttp://tv.example/1.ts\n', 200)
          : http.Response('', 404),
    );
    await t.runAsync(
      () => http.runWithClient(() async {
        await t.tap(find.text('Save'));
        for (var i = 0; i < 100 && saved == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await t.pump();
        }
      }, () => client),
    );
    expect(saved?.type, PlaylistType.m3u);
    expect(saved?.url, link);
    expect(saved?.id, 'p');
    expect(saved?.guideShift, 120);
    expect(saved?.extra, {'later': 1});
  });

  testWidgets('a combined playlist edited keeps what this version does not know', (t) async {
    await keepPlaylists(t, ['a', 'b']);
    Playlist? saved;
    const both = Playlist(
      id: 'c',
      name: 'Both',
      type: PlaylistType.combined,
      url: '',
      members: ['a', 'b'],
      extra: {'later': 1},
    );
    await t.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                saved = await Navigator.of(context)
                    .push<Playlist>(MaterialPageRoute(builder: (_) => const CombinePlaylistsScreen(initial: both))),
            child: const Text('Edit'),
          ),
        ),
      ),
    );
    await t.tap(find.text('Edit'));
    await t.pumpAndSettle();
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(saved?.members, ['a', 'b']);
    expect(saved?.extra, {'later': 1});
  });
}
