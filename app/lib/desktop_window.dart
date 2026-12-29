import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'browser_fullscreen.dart';
import 'platform.dart';

export 'package:window_manager/window_manager.dart' show ResizeEdge;

/// The app's window on a computer. On Windows the native title bar is hidden and the app draws
/// its own (see TitleBar), whose buttons and dragging come here. Tests put a fake in [instance].
class DesktopWindow with WindowListener, WidgetsBindingObserver {
  static DesktopWindow instance = DesktopWindow();

  /// Small enough for the stacked layout of narrow windows, big enough for the title bar.
  static const minimumSize = Size(480, 360);

  /// Whether the app shows its own title bar: on Windows, once [setUp] hid the native one.
  bool ownTitleBar = false;

  /// Whether the window answers, on any computer, its title bar the app's own or not: whether
  /// closing it can ask first, and its full screen be followed.
  @visibleForTesting
  bool reachable = false;

  final maximized = ValueNotifier(false);

  /// The player's full screen: the title bar is hidden while it lasts.
  final fullScreen = ValueNotifier(false);

  /// The player's full screen where the browser has none to give (Safari on an iPhone): the app's
  /// own, drawn turned sideways while the phone is held upright (see Sideways).
  final ownFullScreen = ValueNotifier(false);

  /// Hides Windows' title bar before the first frame, so it never shows. Elsewhere, or if the
  /// window cannot be reached, the native one stays.
  Future<void> setUp() async {
    // A browser's full screen also ends without the app (Esc, its own gesture): the player follows
    if (isWeb) watchBrowserFullScreen((on) => fullScreen.value = on);
    if (!isWindows && !isLinux && !isMacOS) return;
    try {
      await windowManager.ensureInitialized();
      if (isWindows) {
        await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
        await windowManager.setMinimumSize(minimumSize);
        maximized.value = await windowManager.isMaximized();
      }
      windowManager.addListener(this);
      WidgetsBinding.instance.addObserver(this);
      reachable = true;
      ownTitleBar = isWindows;
    } on MissingPluginException {
      // a test host without the plugin
    } on PlatformException {
      // the native bar stays
    }
  }

  Future<void> minimize() => windowManager.minimize();

  Future<void> toggleMaximized() async =>
      await windowManager.isMaximized() ? windowManager.unmaximize() : windowManager.maximize();

  /// Closes the window, once [confirmClose] agrees while [guardClose] holds it. Where it is goes
  /// first: sent to another screen with the keyboard a moment ago, nothing has said so yet.
  Future<void> close() async {
    await _saveNow();
    await windowManager.close();
  }

  /// Asked before the window closes while [guardClose] holds it (its own button, Alt+F4, the
  /// taskbar): true to close all the same. Set by the app.
  Future<bool> Function()? confirmClose;

  var _guarded = false;
  var _asking = false; // the question is on screen

  /// While [on] (something records or is about to), closing the window asks first. Off, the window
  /// closes as ever: one whose app hangs still closes.
  Future<void> guardClose(bool on) async {
    if (!reachable || on == _guarded) return;
    _guarded = on;
    try {
      await windowManager.setPreventClose(on);
    } on Object catch (e) {
      debugPrint('window: guard close: $e');
    }
  }

  @override
  void onWindowClose() => unawaited(_closing());

  Future<void> _closing() async {
    if (!_guarded) return; // not held: it closes by itself
    if (await _mayClose()) await windowManager.destroy();
  }

  /// Quitting without closing the window (Cmd+Q on a Mac) asks too. On Windows Flutter asks this of
  /// every close, Alt+F4 included, before the window hears of it: where it is is kept here too.
  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await _saveNow();
    return await _mayClose() ? AppExitResponse.exit : AppExitResponse.cancel;
  }

  /// What [confirmClose] says while [guardClose] holds the window. Asked once: closing it again
  /// with the question on screen changes nothing.
  Future<bool> _mayClose() async {
    if (!_guarded) return true;
    if (_asking) return false;
    _asking = true;
    try {
      if (!(await confirmClose?.call() ?? true)) return false;
    } finally {
      _asking = false;
    }
    await guardClose(false);
    return true;
  }

  Future<void> startDragging() => windowManager.startDragging();

  Future<void> startResizing(ResizeEdge edge) => windowManager.startResizing(edge);

  /// The player's full screen. media_kit's own does not know the native title bar is hidden and
  /// would leave a frame around the picture, so then window_manager does it. In a browser it is
  /// the browser's, [fullScreen] following what the browser says it did, or the app's own
  /// ([ownFullScreen]) where there is none.
  Future<void> setFullScreen(bool on) async {
    if (isWeb) {
      if (browserHasFullScreen) return setBrowserFullScreen(on);
      ownFullScreen.value = on;
      markOwnFullScreen(on);
      fullScreen.value = on;
      return;
    }
    if (ownTitleBar) {
      await windowManager.setFullScreen(on);
    } else {
      on ? await defaultEnterNativeFullscreen() : await defaultExitNativeFullscreen();
    }
    fullScreen.value = on;
  }

  /// The player's small window (picture in picture, see Pip): the window itself made small, in a
  /// corner of its screen, over the other programs, the title bar hidden.
  final mini = ValueNotifier(false);

  /// How the window was before it went small, to go back to; its bounds in pixels.
  ({Rect bounds, bool maximized, bool fullScreen})? _beforeMini;

  /// Makes the window small for the player, shaped like its picture ([ratio], width to height) in
  /// the lower right corner of the screen it is on, and over the other programs. False when it
  /// cannot (no own title bar: not on Windows).
  Future<bool> enterMini(double ratio) async {
    if (!ownTitleBar) return false;
    if (mini.value) return true;
    try {
      // Out of a full screen and of maximized first: the size it comes back to is the window's own
      final full = fullScreen.value;
      if (full) await windowManager.setFullScreen(false);
      final wasMaximized = await windowManager.isMaximized();
      if (wasMaximized) await windowManager.unmaximize();
      final normal = await _pixels();
      _beforeMini = (bounds: normal, maximized: wasMaximized, fullScreen: full);
      mini.value = true;
      final screens = await _screens();
      final (:area, :scale) =
          screens.where((s) => s.area.contains(normal.center)).firstOrNull ??
          screens.firstOrNull ??
          (area: const Rect.fromLTWH(0, 0, 1280, 720), scale: 1.0);
      final size = miniSize(area.size / scale, ratio) * scale;
      final gap = 24 * scale;
      await windowManager.setMinimumSize(miniMinimum);
      await _moveTo(
        Rect.fromLTWH(area.right - size.width - gap, area.bottom - size.height - gap, size.width, size.height),
      );
      await windowManager.setAspectRatio(ratio);
      await windowManager.setAlwaysOnTop(true);
      return true;
    } on Object catch (e) {
      debugPrint('window: mini: $e');
      await leaveMini();
      return false;
    }
  }

  /// The picture's shape changed while small (another channel): the window takes it, as wide.
  Future<void> fitMini(double ratio) async {
    if (!mini.value) return;
    try {
      final b = await windowManager.getBounds();
      if ((b.width / b.height - ratio).abs() < 0.02) return;
      await windowManager.setAspectRatio(ratio);
      await windowManager.setBounds(Rect.fromLTWH(b.left, b.bottom - b.width / ratio, b.width, b.width / ratio));
    } on Object catch (e) {
      debugPrint('window: mini: $e');
    }
  }

  /// The window as it was before it went small: its size and place, maximized, in full screen.
  Future<void> leaveMini() async {
    final before = _beforeMini;
    if (!mini.value) return;
    _beforeMini = null;
    try {
      await windowManager.setAlwaysOnTop(false);
      await windowManager.setAspectRatio(0);
      await windowManager.setMinimumSize(minimumSize);
      if (before != null) {
        await _moveTo(before.bounds);
        if (before.maximized) await windowManager.maximize();
        if (before.fullScreen) await windowManager.setFullScreen(true);
      }
    } on Object catch (e) {
      debugPrint('window: mini: $e');
    }
    mini.value = false;
  }

  /// The smallest the small window may be made.
  static const miniMinimum = Size(240, 135);

  /// The small window's size on a screen whose free area is [screen]: a quarter of its width, at
  /// least 320 and at most 520, shaped as [ratio]; a tall picture no taller than 45 % of it.
  @visibleForTesting
  static Size miniSize(Size screen, double ratio) {
    var width = (screen.width * 0.25).clamp(320.0, 520.0);
    var height = width / ratio;
    if (height > screen.height * 0.45) {
      height = screen.height * 0.45;
      width = height * ratio;
    }
    return Size(width, height);
  }

  /// The screens' free areas, in pixels, and their scales. In pixels, as the window's place is kept
  /// and compared: the plugins divide each screen by its own scale and the window by that of the
  /// screen it is on, so with screens of different scales the same numbers are two places.
  static Future<List<({Rect area, double scale})>> _screens() async => [
    for (final d in await screenRetriever.getAllDisplays())
      (
        area: _each(
          (d.visiblePosition ?? Offset.zero) & (d.visibleSize ?? d.size),
          (v) => v * (d.scaleFactor ?? 1).toDouble(),
        ),
        scale: (d.scaleFactor ?? 1).toDouble(),
      ),
  ];

  /// Where the window is and how big, in pixels.
  static Future<Rect> _pixels() async {
    final ratio = windowManager.getDevicePixelRatio();
    return _each(await windowManager.getBounds(), (v) => (v * ratio).roundToDouble());
  }

  /// Puts the window at [place], in pixels: once more if it is not there after, as on a screen of
  /// another scale Windows sizes it anew when it comes.
  static Future<void> _moveTo(Rect place) async {
    final to = _each(place, (v) => v.roundToDouble());
    for (var i = 0; i < 2; i++) {
      final ratio = windowManager.getDevicePixelRatio();
      // A little over each: the plugin cuts the decimals off, and the window would drift a pixel
      await windowManager.setBounds(_each(to, (v) => (v + v.sign * 0.1) / ratio));
      if (await _pixels() == to) return;
    }
  }

  static Rect _each(Rect r, double Function(double) f) => Rect.fromLTWH(f(r.left), f(r.top), f(r.width), f(r.height));

  /// Asked of the window each time its size changes: out of a full screen entered maximized,
  /// window_manager reports leaving full screen where it means unmaximized.
  @override
  void onWindowEvent(String eventName) {
    if (!ownTitleBar) {
      // The system's own controls take the window in and out of full screen too (a Mac's green
      // button): the player follows. On Windows only the app does, and says so itself
      if (eventName == 'enter-full-screen') fullScreen.value = true;
      if (eventName == 'leave-full-screen') fullScreen.value = false;
      return;
    }
    const sizes = {'maximize', 'unmaximize', 'restore', 'resized', 'enter-full-screen', 'leave-full-screen'};
    if (sizes.contains(eventName)) windowManager.isMaximized().then((m) => maximized.value = m);
    // "move", "moved", "resize" and "resized" only come of a drag. Of a move with the keyboard (Win
    // and an arrow) nothing does: its new size is seen in [didChangeMetrics], and one that keeps it,
    // on another screen, as the window loses the focus
    if (sizes.contains(eventName) || const {'moved', 'move', 'resize', 'blur'}.contains(eventName)) _saveSoon();
  }

  @override
  void didChangeMetrics() => _saveSoon();

  /// Where it is and how big, kept a moment after it stops moving.
  void _saveSoon() {
    if (!_restored) return;
    _saving?.cancel();
    _saving = Timer(const Duration(milliseconds: 600), () => unawaited(_save()));
  }

  Future<void> _saveNow() {
    _saving?.cancel();
    return _save();
  }

  Timer? _saving;

  /// Whether [restore] has read where it was: before, there is nothing worth keeping over that.
  var _restored = false;

  /// [_pixelsKey] in pixels. Earlier versions kept [_boundsKey], divided by the scale of the screen
  /// it was on: read when there is no other.
  static const _pixelsKey = 'window.pixels', _boundsKey = 'window.bounds', _maximizedKey = 'window.maximized';

  /// The size, place and maximizing it was left with, as the app starts again: unless that is no
  /// longer on a screen (one since unplugged), where the window opens centred as at first. After
  /// the app's preferences store is set up (see main), before the first frame.
  Future<void> restore() async {
    if (!ownTitleBar) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      Rect? kept(String key) {
        final p = (prefs.getString(key) ?? '').split(',').map(double.tryParse).toList();
        return p.length == 4 && !p.contains(null) ? Rect.fromLTWH(p[0]!, p[1]!, p[2]!, p[3]!) : null;
      }

      final pixels = kept(_pixelsKey), before = kept(_boundsKey);
      for (final (:area, :scale) in await _screens()) {
        final bounds = pixels == null ? before : _each(pixels, (v) => v / scale);
        if (bounds == null || !fitsOnAScreen(bounds, [_each(area, (v) => v / scale)])) continue;
        await _moveTo(pixels ?? _each(bounds, (v) => v * scale));
        break;
      }
      if (prefs.getBool(_maximizedKey) ?? false) await windowManager.maximize();
    } on Object catch (e) {
      debugPrint('window: restore: $e'); // where Windows puts it, then
    }
    _restored = true;
  }

  Future<void> _save() async {
    if (!_restored || fullScreen.value || mini.value) return; // the player's: not the window's own size
    try {
      if (await windowManager.isMinimized()) return; // off every screen meanwhile
      final prefs = await SharedPreferences.getInstance();
      final isMaximized = await windowManager.isMaximized();
      // Only what changed: each write is the whole file, and this comes with every loss of the focus
      if (prefs.getBool(_maximizedKey) != isMaximized) await prefs.setBool(_maximizedKey, isMaximized);
      // Maximized, what it goes back to is kept from before
      if (isMaximized) return;
      final b = await _pixels();
      final place = [b.left, b.top, b.width, b.height].join(',');
      if (prefs.getString(_pixelsKey) != place) await prefs.setString(_pixelsKey, place);
    } on Object catch (e) {
      debugPrint('window: save: $e');
    }
  }

  /// Whether a window at [bounds] is usable on one of [screens]: no smaller than it may be, and its
  /// title bar on a screen, where it can be dragged from.
  @visibleForTesting
  static bool fitsOnAScreen(Rect bounds, List<Rect> screens) =>
      bounds.width >= minimumSize.width &&
      bounds.height >= minimumSize.height &&
      screens.any((s) => s.contains(bounds.topCenter + const Offset(0, 16)));
}
