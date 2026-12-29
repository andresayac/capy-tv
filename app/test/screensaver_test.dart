// The screensaver: after the minutes set without input, not while something plays, gone at a key.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/data/profiles.dart';
import 'package:iptv_player/data/settings.dart';
import 'package:iptv_player/l10n/app_localizations.dart';
import 'package:iptv_player/remote/remote_input.dart';
import 'package:iptv_player/ui/screensaver.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<void> app(WidgetTester t, {int minutes = 2}) async {
    SharedPreferences.setMockInitialValues({'screensaverMinutes': minutes});
    final settings = await AppSettings.load();
    final navigator = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      SettingsScope(
        settings: settings,
        child: MaterialApp(
          navigatorKey: navigator,
          localizationsDelegates: const [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => IdleWatcher(navigator: navigator, child: child!),
          home: const Scaffold(body: Text('Home')),
        ),
      ),
    );
  }

  testWidgets('after the minutes set without input, and gone at a key', (t) async {
    await app(t);
    await t.pump(const Duration(seconds: 110));
    expect(find.byType(ScreenSaver, skipOffstage: false), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown); // a key starts the count again
    await t.pump(const Duration(seconds: 110));
    expect(find.byType(ScreenSaver, skipOffstage: false), findsNothing);
    await t.pump(const Duration(seconds: 20));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(ScreenSaver), findsOneWidget);

    await t.sendKeyEvent(LogicalKeyboardKey.select);
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100)); // its fade out
    }
    expect(find.byType(ScreenSaver, skipOffstage: false), findsNothing);
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets('Back (Escape here) leaves it, and is not taken by the screen behind as it comes up', (t) async {
    await app(t);
    await t.pump(const Duration(seconds: 121));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(ScreenSaver), findsOneWidget);
    expect(await t.sendKeyDownEvent(LogicalKeyboardKey.escape), isTrue);
    await t.pump();
    expect(find.byType(ScreenSaver), findsOneWidget, reason: 'it waits for the key to come up');
    // Not taken as it comes up, Android would go back too: Home, or out of the app
    expect(await t.sendKeyUpEvent(LogicalKeyboardKey.escape), isTrue);
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ScreenSaver, skipOffstage: false), findsNothing);
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets('never while something plays, nor when it is off', (t) async {
    nowPlaying.value = (title: 'Heat', subtitle: null);
    addTearDown(() => nowPlaying.value = null);
    await app(t);
    await t.pump(const Duration(minutes: 5));
    expect(find.byType(ScreenSaver, skipOffstage: false), findsNothing);

    nowPlaying.value = null;
    await app(t, minutes: 0);
    await t.pump(const Duration(minutes: 30));
    expect(find.byType(ScreenSaver, skipOffstage: false), findsNothing);
  });

  testWidgets('back after long away, a profile with adult content asks for the PIN as picking it does', (t) async {
    await app(t, minutes: 0);
    final store = ProfileStore.instance;
    Future<void> profiles(Future<void> Function() change) => t.runAsync(change);
    late final String dad;
    await profiles(() async {
      await store.load();
      await store.setPin('1234');
      dad = (await store.add('Dad')).id;
      await store.select(dad);
    });
    addTearDown(() async {
      SharedPreferences.setMockInitialValues({});
      await store.load();
    });
    IdleWatcher.relockAfter = Duration.zero;
    addTearDown(() => IdleWatcher.relockAfter = const Duration(minutes: 20));
    Future<bool> asked() async {
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await t.pumpAndSettle();
      final pad = find.byType(Dialog).evaluate().isNotEmpty;
      if (pad) {
        Navigator.of(t.element(find.byType(Dialog))).pop();
        await t.pumpAndSettle();
        expect(store.choosing, isTrue, reason: 'not given: "Who\'s watching?"');
        await profiles(() => store.select(dad));
      }
      return pad;
    }

    expect(await asked(), isFalse, reason: 'nothing to guard');
    await profiles(() => store.update(store.current.copyWith(adult: true)));
    expect(await asked(), isTrue);
    await profiles(() => store.setDeviceProfile(dad));
    expect(await asked(), isFalse, reason: 'the device opens with it by itself');
    await profiles(() => store.setDeviceProfile(null));
    await profiles(() => store.setPin(null));
    expect(await asked(), isFalse, reason: 'no PIN to ask for');
  });
}
