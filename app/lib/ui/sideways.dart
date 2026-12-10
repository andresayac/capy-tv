import 'package:flutter/widgets.dart';

import '../desktop_window.dart';

/// The player's full screen where the browser has none (Safari on an iPhone, see
/// [DesktopWindow.ownFullScreen]). A page cannot turn the screen there, and the phone may be locked
/// upright: while it is held upright the app is drawn a quarter turn clockwise, to be watched with
/// the phone on its side, top to the left, as the native apps play. Turned for real, the page is
/// landscape already and is drawn as it is.
///
/// Around the whole app, so what opens over the player (its dialogs, messages) turns with it. The
/// tree under it stays the same either way: the screens keep their state.
class Sideways extends StatelessWidget {
  const Sideways({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: DesktopWindow.instance.ownFullScreen,
    builder: (context, on, _) {
      final media = MediaQuery.of(context);
      final turn = on && media.size.height > media.size.width;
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
