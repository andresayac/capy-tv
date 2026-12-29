// Which proxies a page's address may choose (see app_url_web.dart). A file of its own, with nothing
// of the browser's, so its test runs anywhere.

/// Whether [prefix], from ?imgproxy= or kept from an earlier visit, is one the app may use: a path of
/// the page's own server ("/i", through a tunnel) or this computer's ("http://127.0.0.1:8093/i").
/// Anywhere else is refused: a film's address carries the provider's user and password, and a link
/// opened once would send every one of them to whoever wrote it.
bool mayProxyThrough(String prefix) => _ownPath.hasMatch(prefix) || _thisComputer.hasMatch(prefix);

// "//host" and "/\\host" are another server to a browser
final _ownPath = RegExp(r'^/([^/\\].*)?$');
final _thisComputer = RegExp(r'^http://(localhost|127\.0\.0\.1|\[::1\])(:\d{1,5})?(/.*)?$');
