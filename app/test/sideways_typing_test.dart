// The web app installed on a phone held upright is drawn turned, and upright while the keyboard is
// up (see Sideways). The keyboard coming up lays the screen out anew: the field typed in must stay
// the same one, focused, or the keyboard goes, the app turns back and nothing can be typed.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/data/library.dart';
import 'package:iptv_player/data/playlists.dart';
import 'package:iptv_player/data/profiles.dart';
import 'package:iptv_player/data/settings.dart';
import 'package:iptv_player/device.dart';
import 'package:iptv_player/main.dart';
import 'package:iptv_player/remote/remote_input.dart';
import 'package:iptv_player/ui/ai_settings.dart';
import 'package:iptv_player/ui/common.dart';
import 'package:iptv_player/ui/home_screen.dart';
import 'package:iptv_player/ui/playlists_screen.dart';
import 'package:iptv_player/ui/profiles_screen.dart';
import 'package:iptv_player/ui/search_tab.dart';
import 'package:iptv_player/ui/sideways.dart';
import 'package:iptv_player/ui/sync_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ui_test.dart' show FakeSource;

const _playlist = Playlist(id: 'p', name: 'My provider', type: PlaylistType.xtream, url: 'http://x', username: 'u');

int _turns(WidgetTester t) => t
    .widget<RotatedBox>(find.descendant(of: find.byType(Sideways), matching: find.byType(RotatedBox)).first)
    .quarterTurns;

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// The whole app as opened from the Home Screen of a phone held upright, with [screen] open.
Future<void> _open(WidgetTester t, Widget screen) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final settings = await AppSettings.load();
  await t.pumpWidget(
    SettingsScope(
      settings: settings,
      child: const IptvApp(locale: Locale('en')),
    ),
  );
  await _settle(t);
  appNavigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => screen));
  await _settle(t);
}

/// Taps [field] and brings the keyboard up and down, as the browser does.
Future<void> _type(WidgetTester t, Finder field, {bool putAway = true}) async {
  expect(_turns(t), 1);
  await t.ensureVisible(field);
  await _settle(t);
  await t.tap(field);
  await _settle(t);
  final editable = find.descendant(of: field, matching: find.byType(EditableText), skipOffstage: false);
  final before = t.state<EditableTextState>(editable);
  expect(before.widget.focusNode.hasFocus, isTrue);
  expect(t.testTextInput.isVisible, isTrue);

  t.testTextInput.log.clear();
  t.view.viewInsets = const FakeViewPadding(bottom: 300);
  await _settle(t);
  expect(_turns(t), 0, reason: 'upright, as the keyboard is');
  expect(t.state<EditableTextState>(editable), same(before), reason: 'the same field, not one built anew');
  expect(before.widget.focusNode.hasFocus, isTrue);
  expect(t.testTextInput.isVisible, isTrue, reason: 'the keyboard stays');
  // Nor let go of for a moment: a browser closes the keyboard at once
  expect([
    for (final call in t.testTextInput.log) call.method,
  ], isNot(anyOf(contains('TextInput.hide'), contains('TextInput.clearClient'))));
  t.testTextInput.enterText('film');
  await _settle(t);
  expect(before.widget.controller.text, 'film');

  // The keyboard put away: landscape again, with what was typed
  if (!putAway) return;
  t.view.resetViewInsets();
  await _settle(t);
  expect(_turns(t), 1);
  expect(t.state<EditableTextState>(editable), same(before));
  expect(before.widget.controller.text, 'film');
}

Finder _form<T>() => find.descendant(of: find.byType(T), matching: find.byType(Scrollable)).first;

void main() {
  // The app's own font: with the tests', twice as wide, less fits, and the button of the screen below
  // that took the focus was out of sight, never built
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final inter = FontLoader('Inter');
    for (final f in Directory('assets/fonts').listSync().whereType<File>().where((f) => f.path.contains('Inter'))) {
      inter.addFont(f.readAsBytes().then(ByteData.sublistView));
    }
    await inter.load();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ProfileStore.instance.load();
    currentLibrary.value = await Library.load('p', mainProfileId);
    landscapeWebApp = true;
  });
  tearDown(() {
    landscapeWebApp = false;
    currentLibrary.value = null;
  });

  testWidgets('a search', (t) async {
    await _open(t, HomeScreen(playlist: _playlist, source: FakeSource()));
    await t.tap(find.byIcon(Icons.search_rounded).first);
    await _settle(t);
    await _type(t, find.descendant(of: find.byType(SearchTab), matching: find.byType(TextField)));
  });

  testWidgets('signing in to sync', (t) async {
    await _open(t, const SyncScreen());
    await _type(t, find.byType(TextFormField).first);
  });

  // Each field: one lower down scrolls as the form is laid out anew
  for (final label in ['Name', 'Server URL', 'Username', 'Password']) {
    testWidgets('adding a playlist: $label', (t) async {
      await _open(t, const AddPlaylistScreen());
      final field = find.widgetWithText(TextFormField, label, skipOffstage: false);
      await t.scrollUntilVisible(field, 80, scrollable: _form<AddPlaylistScreen>());
      await _type(t, field);
    });
  }

  testWidgets('naming combined playlists', (t) async {
    await _open(t, const CombinePlaylistsScreen());
    await _type(t, find.byType(TextFormField));
  });

  testWidgets('naming a profile', (t) async {
    await _open(t, const EditProfileScreen());
    await _type(t, find.byType(TextFormField));
  });

  testWidgets('a dialog: the AI service', (t) async {
    await _open(t, const Scaffold(body: SingleChildScrollView(child: AiSettingsPanel())));
    await t.tap(find.byType(SecondaryButton).first);
    await _settle(t);
    // Not put away: a dialog takes a moment to give the keyboard's room back, too low meanwhile
    await _type(t, find.byType(TextFormField).at(1), putAway: false);
  });
}
