// Movie night where no phone can get to the page to vote on: said, rather than a screen with no code.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/data/catalog.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/data/models.dart';
import 'package:iptv_player/data/settings.dart';
import 'package:iptv_player/data/surprise.dart';
import 'package:iptv_player/remote/companion_server.dart';
import 'package:iptv_player/ui/connect_screen.dart';
import 'package:iptv_player/ui/movie_night_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ui_test.dart' show FakeSource, app;
import 'ui_test.dart' as ui;

void main() {
  final data = CatalogData(
    live: const [],
    movies: [
      for (var i = 0; i < 6; i++)
        Movie(id: '$i', name: 'Film $i', poster: 'http://x/$i.jpg', genre: 'Comedy', rating: 8),
    ],
    series: const [],
  );

  Future<void> open(WidgetTester t, InternetAddress address) async {
    SharedPreferences.setMockInitialValues({});
    ui.settings = await AppSettings.load();
    ui.library = await Library.load('test', mainProfileId);
    CompanionServer.instance.bindOverride = address;
    addTearDown(() => CompanionServer.instance.bindOverride = null);
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      await t.pumpWidget(app(MovieNightScreen(source: FakeSource(), data: data, mood: Mood.laugh, series: false)));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  // Left, the server would go on for a while for a phone that comes back
  Future<void> leave(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(CompanionServer.instance.stop);
  }

  final noNetwork = find.text('Connect this device to Wi-Fi or Ethernet to use your phone.');

  testWidgets('with the page served, its code', (t) async {
    await open(t, InternetAddress.loopbackIPv4);
    expect(find.byType(QrCard), findsOneWidget);
    expect(noNetwork, findsNothing);
    await leave(t);
  });

  testWidgets('without, why there is none', (t) async {
    await open(t, InternetAddress('203.0.113.1')); // no address of this machine: nothing can listen on it
    expect(find.byType(QrCard), findsNothing);
    expect(noNetwork, findsOneWidget);
    await leave(t);
  });
}
