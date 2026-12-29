// The window's size and place from last time are only put back where they are still usable; the
// player's small window is sized to the screen and the picture. Closing it asks first while
// something records, on every computer.
import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptv_player/desktop_window.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart' show windowManager;

/// A window on Windows and its screens, as the two plugins see them: all in pixels underneath, the
/// window's numbers divided by the scale of the screen it is on, each screen's by its own.
class FakeDesktop {
  FakeDesktop(this.binding, this.screens, this.window) {
    _rescale();
    binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(const MethodChannel('window_manager'), _call)
      ..setMockMethodCallHandler(
        const MethodChannel('dev.leanflutter.plugins/screen_retriever'),
        (_) async => {
          'displays': [
            for (final (i, s) in screens.indexed)
              {
                'id': '$i',
                'name': '$i',
                'size': {'width': s.area.width / s.scale, 'height': s.area.height / s.scale},
                'scaleFactor': s.scale,
                'visiblePosition': {'dx': s.area.left / s.scale, 'dy': s.area.top / s.scale},
                'visibleSize': {'width': s.area.width / s.scale, 'height': s.area.height / s.scale},
              },
          ],
        },
      );
  }

  final TestWidgetsFlutterBinding binding;
  final List<({Rect area, double scale})> screens;
  Rect window; // in pixels
  bool minimized = false;
  final calls = <String>[];

  TestFlutterView get _view => binding.platformDispatcher.views.first;

  double get _scale => screens.firstWhere((s) => s.area.contains(window.center), orElse: () => screens.first).scale;

  void _rescale() => _view.devicePixelRatio = _scale;

  Future<Object?> _call(MethodCall c) async {
    calls.add(c.method);
    final a = c.arguments;
    switch (c.method) {
      case 'getBounds':
        final r = (a as Map)['devicePixelRatio'] as double;
        return {'x': window.left / r, 'y': window.top / r, 'width': window.width / r, 'height': window.height / r};
      case 'setBounds':
        final r = (a as Map)['devicePixelRatio'] as double;
        double at(String k) => ((a[k] as double) * r).truncateToDouble(); // to int, as the plugin does
        final had = _scale;
        window = Rect.fromLTWH(at('x'), at('y'), at('width'), at('height'));
        // Come to a screen of another scale, Windows sizes it anew
        final size = window.size * (_scale / had);
        window = window.topLeft & Size(size.width.roundToDouble(), size.height.roundToDouble());
        _rescale();
        return true;
      case 'isMinimized':
        return minimized;
      case final m when m.startsWith('is'):
        return false;
    }
    return true;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() {
    binding.platformDispatcher.views.first.reset();
    for (final c in ['window_manager', 'dev.leanflutter.plugins/screen_retriever']) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(c), null);
    }
  });
  const laptop = Rect.fromLTWH(0, 0, 1280, 672); // 1080p at 150 %, the taskbar left out
  const second = Rect.fromLTWH(1280, 0, 1920, 1040);

  test('back where it was when that is on a screen, its title bar to drag it by', () {
    expect(DesktopWindow.fitsOnAScreen(const Rect.fromLTWH(100, 80, 1000, 560), [laptop]), isTrue);
    expect(DesktopWindow.fitsOnAScreen(const Rect.fromLTWH(1500, 100, 1280, 720), [laptop, second]), isTrue);
  });

  test('not on a screen since unplugged, nor with its title bar out of reach, nor too small', () {
    expect(DesktopWindow.fitsOnAScreen(const Rect.fromLTWH(1500, 100, 1280, 720), [laptop]), isFalse);
    expect(DesktopWindow.fitsOnAScreen(const Rect.fromLTWH(100, -400, 1000, 560), [laptop]), isFalse);
    expect(DesktopWindow.fitsOnAScreen(const Rect.fromLTWH(100, 80, 200, 150), [laptop]), isFalse);
    expect(DesktopWindow.fitsOnAScreen(const Rect.fromLTWH(100, 80, 1000, 560), const []), isFalse);
  });

  test('the small window: a quarter of the screen wide, shaped like the picture', () {
    expect(DesktopWindow.miniSize(laptop.size, 16 / 9), const Size(320, 180));
    expect(DesktopWindow.miniSize(second.size, 16 / 9), const Size(480, 270));
    // 4K at 100 %: no wider than 520
    expect(DesktopWindow.miniSize(const Size(3840, 2120), 16 / 9).width, 520);
    // A tall picture (a phone's video) no taller than 45 % of the screen
    final tall = DesktopWindow.miniSize(second.size, 9 / 16);
    expect(tall.height, closeTo(1040 * 0.45, 0.01));
    expect(tall.width, closeTo(1040 * 0.45 * 9 / 16, 0.01));
  });

  // A screen at 100 % and another at 150 %, both of 1920x1080, the taskbar left out
  const at100 = (area: Rect.fromLTWH(0, 0, 1920, 1040), scale: 1.0);
  const at150 = (area: Rect.fromLTWH(1920, 0, 1920, 1020), scale: 1.5);

  test('the small window goes to the corner of the screen it is on, whatever the scale of the others', () async {
    const was = Rect.fromLTWH(2101, 101, 1501, 851);
    final desktop = FakeDesktop(binding, [at100, at150], was);
    final w = DesktopWindow()..ownTitleBar = true;
    expect(await w.enterMini(16 / 9), isTrue);
    // 320x180 and 24 from the edges at that screen's scale
    expect(desktop.window, const Rect.fromLTWH(3840 - 480 - 36, 1020 - 270 - 36, 480, 270));
    await w.leaveMini();
    expect(desktop.window, was);
  });

  group('put back where it was left,', () {
    const laptop = (area: Rect.fromLTWH(0, 0, 1920, 1008), scale: 1.5);
    const external = (area: Rect.fromLTWH(1920, 0, 1920, 1040), scale: 1.0);
    const start = Rect.fromLTWH(77, 54, 1766, 928); // on the main screen, as main.cpp makes it
    const left = Rect.fromLTWH(2100, 100, 1280, 720);

    test('on a screen of another scale than the main one', () async {
      SharedPreferences.setMockInitialValues({'window.pixels': '2100.0,100.0,1280.0,720.0'});
      final desktop = FakeDesktop(binding, [laptop, external], start);
      await (DesktopWindow()..ownTitleBar = true).restore();
      expect(desktop.window, left);
    });

    test('and the other way around: the main one at 100 %', () async {
      SharedPreferences.setMockInitialValues({'window.pixels': '2101.0,101.0,1501.0,851.0'});
      final desktop = FakeDesktop(binding, [at100, at150], const Rect.fromLTWH(320, 160, 1280, 720));
      await (DesktopWindow()..ownTitleBar = true).restore();
      expect(desktop.window, const Rect.fromLTWH(2101, 101, 1501, 851));
    });

    test('as an earlier version kept it: divided by the scale of its screen', () async {
      SharedPreferences.setMockInitialValues({'window.bounds': '2100.0,100.0,1280.0,720.0'});
      final desktop = FakeDesktop(binding, [laptop, external], start);
      await (DesktopWindow()..ownTitleBar = true).restore();
      expect(desktop.window, left);
    });

    test('unless that screen is gone', () async {
      SharedPreferences.setMockInitialValues({'window.pixels': '2100.0,100.0,1280.0,720.0'});
      final desktop = FakeDesktop(binding, [laptop], start);
      await (DesktopWindow()..ownTitleBar = true).restore();
      expect(desktop.window, start);
    });
  });

  testWidgets('a place given with the keyboard is kept: no event of a drag comes with it', (t) async {
    SharedPreferences.setMockInitialValues({});
    final desktop = FakeDesktop(binding, [at100, at150], const Rect.fromLTWH(320, 160, 1280, 720));
    final w = DesktopWindow()..ownTitleBar = true;
    final prefs = await SharedPreferences.getInstance();
    String? kept() => prefs.getString('window.pixels');
    w.didChangeMetrics(); // the window as it is made, before it is put back
    await t.pump(const Duration(seconds: 1));
    expect(kept(), isNull);
    await w.restore();

    desktop.window = const Rect.fromLTWH(0, 0, 960, 1040); // Win+Left
    w.didChangeMetrics();
    await t.pump(const Duration(seconds: 1));
    expect(kept(), '0.0,0.0,960.0,1040.0');

    desktop.window = const Rect.fromLTWH(100, 0, 960, 1040); // moved only: seen as it loses the focus
    w.onWindowEvent('blur');
    await t.pump(const Duration(seconds: 1));
    expect(kept(), '100.0,0.0,960.0,1040.0');

    desktop.window = const Rect.fromLTWH(200, 0, 960, 1040); // or as its own button closes it
    await w.close();
    expect(kept(), '200.0,0.0,960.0,1040.0');
    expect(desktop.calls.last, 'close');

    desktop.window = const Rect.fromLTWH(300, 0, 960, 1040); // or Alt+F4
    expect(await w.didRequestAppExit(), AppExitResponse.exit);
    expect(kept(), '300.0,0.0,960.0,1040.0');

    // Minimized, it loses the focus too, and Windows says it is far off every screen
    desktop
      ..minimized = true
      ..window = const Rect.fromLTWH(-32000, -32000, 160, 28);
    w.onWindowEvent('blur');
    await t.pump(const Duration(seconds: 1));
    expect(kept(), '300.0,0.0,960.0,1040.0');
  });

  group('closing while something records', () {
    test('asks on every computer, its title bar the system\'s or not', () async {
      final desktop = FakeDesktop(binding, [at100], const Rect.fromLTWH(320, 160, 1280, 720));
      final w = DesktopWindow();
      await w.setUp();
      addTearDown(() {
        windowManager.removeListener(w);
        WidgetsBinding.instance.removeObserver(w);
      });
      expect(w.reachable, isTrue);
      var answer = false;
      w.confirmClose = () async => answer;
      expect(await w.didRequestAppExit(), AppExitResponse.exit, reason: 'nothing records');
      await w.guardClose(true);
      expect(desktop.calls, contains('setPreventClose'));
      expect(await w.didRequestAppExit(), AppExitResponse.cancel);
      w.onWindowClose();
      await pumpEventQueue();
      expect(desktop.calls, isNot(contains('destroy')));
      answer = true;
      w.onWindowClose();
      await pumpEventQueue();
      expect(desktop.calls.last, 'destroy');
      expect(await w.didRequestAppExit(), AppExitResponse.exit, reason: 'not asked again on its way out');
    });

    test('asks once, however many times it is closed, and again after "Keep open"', () async {
      FakeDesktop(binding, [at100], const Rect.fromLTWH(320, 160, 1280, 720));
      final w = DesktopWindow()..reachable = true;
      var asked = 0;
      var answer = Completer<bool>();
      w.confirmClose = () {
        asked++;
        return answer.future;
      };
      await w.guardClose(true);
      w.onWindowClose();
      w.onWindowClose();
      await pumpEventQueue();
      expect(asked, 1);
      answer.complete(false);
      await pumpEventQueue();
      answer = Completer<bool>();
      w.onWindowClose();
      await pumpEventQueue();
      expect(asked, 2);
    });
  });

  test('the system\'s own way in and out of full screen is followed, but on Windows', () {
    final mac = DesktopWindow();
    mac.onWindowEvent('enter-full-screen');
    expect(mac.fullScreen.value, isTrue);
    mac.onWindowEvent('leave-full-screen');
    expect(mac.fullScreen.value, isFalse);
  });
}
