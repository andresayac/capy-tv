// The guide goes back a few days, for what channels with catch-up kept.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/data/epg.dart';
import 'package:iptv_player/data/models.dart';
import 'package:iptv_player/l10n/app_localizations.dart';
import 'package:iptv_player/ui/common.dart';
import 'package:iptv_player/ui/guide_screen.dart';

import 'ui_test.dart' show FakeSource;

void main() {
  testWidgets("yesterday's programmes are a chip away, not past the start of today's grid", (t) async {
    t.view.physicalSize = const Size(1600, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day - 1, 0, 5);
    final guide = EpgGuide({
      'one.tv': [EpgEntry(title: 'Late film', start: yesterday, end: yesterday.add(const Duration(hours: 2)))],
    });
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GuideScreen(
          source: FakeSource(),
          guide: ValueNotifier(guide),
          categories: const [Category(id: '1', name: 'News')],
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Late film'), findsNothing, reason: 'today starts just before now');
    await t.tap(find.text('Yesterday'));
    await t.pumpAndSettle();
    expect(find.text('Late film'), findsOneWidget);
  });

  Future<void> open(WidgetTester t, {EpgGuide? guide, int categories = 1}) async {
    t.view.physicalSize = const Size(1600, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GuideScreen(
          source: FakeSource(),
          guide: ValueNotifier(guide ?? EpgGuide(const {})),
          categories: [for (var i = 0; i < categories; i++) Category(id: '$i', name: 'Category $i')],
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('tomorrow too, a channel with no guide says so, or that it is on its way', (t) async {
    for (final (guide, says) in [
      (EpgGuide(const {}), 'No guide data for this channel'),
      (EpgGuide.loading, 'Loading the guide…'),
    ]) {
      await open(t, guide: guide);
      await t.tap(find.text('Tomorrow'));
      await t.pumpAndSettle();
      expect(find.text(says), findsOneWidget);
      expect(t.getSize(find.text(says)).width, greaterThan(50));
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('the chips of hundreds of categories are not made again each minute, nor for a day or another', (
    t,
  ) async {
    await open(t, categories: 300);
    Map<String, AppChip> chips() => {
      for (final e in find.byType(AppChip).evaluate())
        if ((e.widget as AppChip).label.startsWith('Category')) (e.widget as AppChip).label: e.widget as AppChip,
    };
    int made(Map<String, AppChip> before) => chips().entries.where((e) => !identical(before[e.key], e.value)).length;
    final first = chips();
    expect(first, hasLength(300));
    await t.pump(const Duration(minutes: 1));
    expect(made(first), lessThan(2), reason: 'a minute later');
    await t.tap(find.text('Tomorrow'));
    await t.pumpAndSettle();
    expect(made(first), lessThan(2), reason: 'another day');
    await t.tap(find.text('Category 1'));
    await t.pumpAndSettle();
    expect(made(first), lessThan(3), reason: 'another category: it and the one before');
    expect(chips()['Category 1']!.selected, isTrue);
    expect(chips()['Category 0']!.selected, isFalse);
  });
}
