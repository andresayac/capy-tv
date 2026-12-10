// Away from the web there is no browser: the window's full screen is DesktopWindow's. See
// browser_fullscreen.dart.

/// Whether the browser can put the page in full screen: there is no browser here.
bool get browserHasFullScreen => false;

/// Puts the page in full screen or takes it out: nothing to do.
Future<void> setBrowserFullScreen(bool on) async {}

/// Calls [changed] each time the page goes in or out of full screen: it never does.
void watchBrowserFullScreen(void Function(bool on) changed) {}

/// Marks the page while the app makes its own full screen: there is no page.
void markOwnFullScreen(bool on) {}
