import 'package:flutter/widgets.dart';

import '../desktop_window.dart';
import '../device.dart';

/// The app drawn landscape on a phone held upright, where a page cannot turn the screen and the
/// phone may be locked upright: a quarter turn clockwise, to be watched with the phone on its
/// side, top to the left, as the native apps are. Turned for real, the page is landscape already
/// and is drawn as it is.
///
/// - The player's full screen where the browser has none (Safari on an iPhone, see
///   [DesktopWindow.ownFullScreen]).
/// - The app opened from the Home Screen ([landscapeWebApp]), always, as the native apps: but not
///   while the keyboard is up, which the phone shows upright whatever the page, so what is typed is
///   seen upright too.
///
/// Around the whole app, so what opens over a screen (its dialogs, messages) turns with it. The
/// tree under it stays the same either way: the screens keep their state.
class Sideways extends StatelessWidget {
  const Sideways({super.key, required this.child, this.always});

  final Widget child;

  /// Whether the app is always landscape; [landscapeWebApp] when not given (tests give it).
  final bool? always;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: DesktopWindow.instance.ownFullScreen,
    builder: (context, fullScreen, _) {
      final media = MediaQuery.of(context);
      final upright = media.size.height > media.size.width;
      final typing = media.viewInsets.bottom > 0;
      final turn = upright && (fullScreen || ((always ?? landscapeWebApp) && !typing));
      return MediaQuery(
        data: turn ? turned(media) : media,
        child: RotatedBox(quarterTurns: turn ? 1 : 0, child: child),
      );
    },
  );

  /// What the screens see, a quarter turn clockwise: the size the other way round, and each
  /// edge's inset (the notch, the home bar) on the side it ends up on.
  static MediaQueryData turned(MediaQueryData media) {
    // Turned clockwise, the screen's top edge is the app's left, its right the app's top...
    EdgeInsets turn(EdgeInsets e) => EdgeInsets.fromLTRB(e.top, e.right, e.bottom, e.left);
    return media.copyWith(
      size: media.size.flipped,
      padding: turn(media.padding),
      viewPadding: turn(media.viewPadding),
      viewInsets: turn(media.viewInsets),
      systemGestureInsets: turn(media.systemGestureInsets),
    );
  }
}
