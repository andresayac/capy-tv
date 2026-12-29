// A kids profile and a movie whose rating for adults only its own record says: the PIN, whichever Play
// is pressed and however early.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/data/catalog.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/data/models.dart';
import 'package:iptv_player/data/profiles.dart';
import 'package:iptv_player/data/settings.dart';
import 'package:iptv_player/data/source.dart';
import 'package:iptv_player/ui/catalog.dart';
import 'package:iptv_player/ui/common.dart';
import 'package:iptv_player/ui/detail_screens.dart';
import 'package:iptv_player/ui/surprise_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ui_test.dart' show FakeSource, app;
import 'ui_test.dart' as ui;

const _listed = Movie(id: '5', name: 'A Film', poster: 'http://x/p.jpg', genre: 'Family', rating: 8);

class _Source extends FakeSource implements MovieDetails {
  _Source(this.detail);

  Future<Movie> Function() detail;

  @override
  Future<Movie> movieDetail(Movie m) => detail();

  @override
  Future<List<Movie>> movies([String? categoryId]) async => const [_listed];

  // As far as playing gets here, with no player: the page says why it cannot
  @override
  String movieUrl(Movie m) => throw const SourceException(SourceError.timeout);
}

Movie _rated(String? rating) => Movie(id: '5', name: 'A Film', poster: 'http://x/p.jpg', ageRating: rating);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ui.settings = await AppSettings.load();
    ui.library = await Library.load('test', mainProfileId);
  });

  Future<void> show(WidgetTester t, Widget screen) async {
    final store = ProfileStore.instance;
    await t.runAsync(() async {
      await store.load();
      await store.setPin('1234');
      await store.select((await store.add('Kid', kids: true)).id);
    });
    addTearDown(store.load);
    t.view.physicalSize = const Size(1280, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(app(screen));
  }

  Future<void> wait(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 250));
    }
  }

  final pin = find.textContaining('PIN');
  final plays = find.text('The server is not responding.');

  testWidgets('Play on its page before the record is in waits for it', (t) async {
    final record = Completer<Movie>();
    await show(t, MovieDetailScreen(source: _Source(() => record.future), movie: _listed));
    await t.pump();
    await t.tap(find.text('Play'));
    await t.pump(const Duration(milliseconds: 300));
    expect((pin.evaluate().length, plays.evaluate().length), (0, 0));
    record.complete(_rated('R'));
    await wait(t);
    expect(pin, findsWidgets);
    expect(plays, findsNothing);
  });

  testWidgets('and with one that failed asks for it again', (t) async {
    final source = _Source(() async => throw const SourceException(SourceError.timeout));
    await show(t, MovieDetailScreen(source: source, movie: _listed));
    await wait(t);
    source.detail = () async => _rated('TV-MA');
    await t.tap(find.text('Play'));
    await wait(t);
    expect(pin, findsWidgets);
    expect(plays, findsNothing);
  });

  testWidgets('one its record does not rate plays, and one whose record never comes', (t) async {
    final source = _Source(() async => _rated(null));
    await show(t, MovieDetailScreen(source: source, movie: _listed));
    await wait(t);
    await t.tap(find.text('Play'));
    await wait(t);
    expect(plays, findsOneWidget);
    ScaffoldMessenger.of(t.element(find.byType(MovieDetailScreen))).removeCurrentSnackBar();
    await t.pumpWidget(const SizedBox());
    source.detail = () => Completer<Movie>().future;
    await t.pumpWidget(app(MovieDetailScreen(source: source, movie: _listed)));
    await t.pump();
    await t.tap(find.text('Play'));
    await t.pump(const Duration(seconds: 7));
    await wait(t);
    expect(pin, findsNothing);
    expect(plays, findsOneWidget);
  });

  testWidgets('from a carousel or a card', (t) async {
    final item = CatalogItem.movie(_Source(() async => _rated('18+')), _listed);
    await show(
      t,
      Scaffold(
        body: Builder(
          builder: (context) =>
              PrimaryButton(icon: Icons.play_arrow, label: 'Play', onPressed: () => item.play!(context)),
        ),
      ),
    );
    await t.tap(find.text('Play'));
    await wait(t);
    expect(pin, findsWidgets);
  });

  testWidgets('from a carousel that moved on while the record came, but not from a screen left', (t) async {
    for (final left in [false, true]) {
      final record = Completer<Movie>();
      final item = CatalogItem.movie(_Source(() => record.future), _listed);
      final gone = ValueNotifier(false);
      await show(
        t,
        Scaffold(
          body: ValueListenableBuilder(
            valueListenable: gone,
            builder: (_, gone, _) => gone
                ? const Text('the next one')
                : Builder(
                    builder: (context) =>
                        PrimaryButton(icon: Icons.play_arrow, label: 'Play', onPressed: () => item.play!(context)),
                  ),
          ),
        ),
      );
      await t.tap(find.text('Play'));
      await t.pump();
      if (left) {
        final navigator = Navigator.of(t.element(find.text('Play')));
        unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('elsewhere')))));
        await wait(t);
      }
      gone.value = true;
      await t.pump();
      record.complete(_rated('R'));
      await wait(t);
      expect(pin, left ? findsNothing : findsWidgets);
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('and from "Surprise me"', (t) async {
    final source = _Source(() async => _rated('R'));
    await show(t, SurpriseScreen(source: source, catalog: Catalog(source)));
    await wait(t);
    await t.tap(find.text('With the family'));
    await t.pump();
    await t.tap(find.widgetWithIcon(PrimaryButton, Icons.casino_outlined));
    await wait(t);
    await t.tap(find.text('Play'));
    await wait(t);
    expect(pin, findsWidgets);
  });
}
