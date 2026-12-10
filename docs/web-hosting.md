# Web hosting and installation on iPhone

Capy TV's Flutter web build can be added to an iPhone or iPad Home Screen. It
opens in its own window, with the Capy TV icon. Distribution is through your
HTTPS website; there is no App Store package or signing certificate involved.

## Build and upload

From PowerShell at the repository root:

```powershell
.\app\tool\build_web.ps1
```

The script creates `release/CapyTV-web.zip` and
`release/INSTRUCCIONES-WEB.txt`. Extract the archive and upload **all its
contents** to the site's public directory, including `.htaccess` on Apache.
`index.html` must be directly in that directory. Flutter and Node are needed
only on the build machine, not on the hosting server.

The default location is the domain root (`https://example.com/`). For a
subdirectory such as `https://example.com/capytv/`, build with:

```powershell
.\app\tool\build_web.ps1 -BaseHref /capytv/
```

The manifest's ID, scope and start URL are relative to that directory. Keep
the domain and installation path stable across updates. Extract a new archive
into the same directory to publish an update, then reopen the app. The Apache
configuration asks browsers to revalidate application files. On other servers,
configure `application/wasm` for `.wasm`, JavaScript MIME types for `.js`/`.mjs`,
and cache revalidation for HTML, scripts, manifests and styles.

The renderer, player and app assets are included in the archive. The build
does not import `.env` or embed any provider or AI credentials. TMDB features
require a separate build with your own `TMDB_API_KEY`; any values compiled into
a browser app can be read by its visitors.

Hosting templates such as Hestia's nginx serve `.js`, `.css`, `.json` and
`.wasm` with a cache lifetime of years, ignoring `.htaccess`, and Cloudflare
keeps them as long. So the generated index names every file by its release,
and only the index itself must be revalidated:

- the application script and the loose files the index loads (`manifest.json`,
  `pwa-install.*`, the icons) carry a release-specific `?v=` query;
- `canvaskit/` (the renderer) and `movi/` (the file player) are moved into a
  subfolder named after a hash of their contents, and the app's assets are
  copied into `assets-v/<hash>/`. A release adds a folder only where something
  in it changed. `assets/` also stays in place, because media_kit loads its
  `hls.js` from there by a fixed path.

`window.capyDirs` in the published `index.html` names the folders in use; older
subfolders of `canvaskit/`, `movi/` and `assets-v/` can be deleted a few days
after an update. Do not let Cloudflare cache the index; if it did before, purge
that page once.

The web sync reader uses a browser-compatible gzip codec for the same encrypted
format used by native devices. On its first successful sync after this update,
it replays the account's items once, recovering lists an earlier browser build
skipped. Local edits and deletion history are retained. A decryption failure no
longer advances the revision or reports the unread data as up to date.

## Install on iPhone or iPad

1. Open the HTTPS website in Safari.
2. Open **Share** (possibly inside Safari's menu).
3. Choose **Add to Home Screen**.
4. Leave **Open as Web App** enabled if that option appears, then tap **Add**.

See [Apple's installation instructions](https://support.apple.com/guide/iphone/iphea86e5236/ios).
An installation tip appears on iOS after Flutter's first frame. It opens a
Spanish or English guide according to the browser's language. Dismissing it
hides the tip for that browser session; an installed app never shows it.
iPadOS desktop mode is detected through its touch-capable Mac-style identity.

### Full screen and rotation on iPhone

Safari on iPhone lets only a `<video>` go full screen, never a page, and a page
cannot lock the orientation. There, the player's full screen button makes the
app's own full screen: while the phone is upright the player is drawn turned a
quarter clockwise, to be watched with the phone on its side (top to the left),
even with Portrait Orientation Lock on. Turned sideways for real, the page is
landscape already and is shown unturned. In a Safari tab the browser's bars stay;
opened from the Home Screen icon the app fills the screen. iPad, Android and
computers use the browser's own full screen, and leaving it with Esc or the
browser's gesture updates the player's button.

### Always landscape once installed

Opened from the Home Screen on a phone or a tablet, the app is always landscape,
as the native apps are. Android's browsers follow the manifest's
`"orientation": "landscape"`. Safari ignores it, so on an iPhone or an iPad held
upright the whole app is drawn turned a quarter clockwise, as in the player's
own full screen; while the keyboard is up (adding a list, a search, signing in)
it is drawn upright, as the keyboard is. The status bar is opaque, so the turned
app's left edge is never under it. In a browser tab the app keeps the
orientation the phone has.

### Phones and tablets in a browser

Flutter draws there in JavaScript, every frame on the page's own thread
(WebAssembly does not run on iPhones yet), far slower than the native apps. On a
touch screen the app draws at two pixels per point rather than three (56 % fewer
pixels on a 3x iPhone), keeps its backdrops still, and keeps and fetches fewer
images at once. The sync password (Argon2id, about 5 s on a desktop) is
stretched in a worker, `argon2_worker.js`, which `build_web.ps1` compiles; a
build without it stretches it on the page, more slowly to the eye.

Installation does not imply offline playback: there is no offline cache of
channels, films or the application shell. A service worker is not needed for
this iPhone installation flow. Flutter's generated legacy worker removes older
Flutter workers rather than caching this application.

## Validate on the published site

If the web app signs in to a sync API on another domain, that server must allow
the web origin with `CORS_ORIGINS=https://capytv.dayax.net` and run the updated
server binary/image. See [the sync server's CORS setup](../server/README.md#a-web-app-on-another-domain-cors).

- Confirm the correct icon and name appear when adding the app to Home Screen.
- Launch it from the icon and confirm the installation tip is hidden.
- Add a provider, reopen the app and check the provider is still saved.
- Play both a live HLS channel and an on-demand video; check sound, seeking and
  rotation on a physical iPhone. Desktop emulation does not prove iOS decoding.
- On an iPhone held upright, tap the player's full screen button: the picture
  turns sideways and its controls answer taps; tap it again to go back.

The provider and its media hosts must allow the browser's cross-origin requests
(CORS). HTTP resources can be blocked when the app uses HTTPS. A PWA cannot
remove these restrictions or add codecs that iOS cannot decode. The local
`tools/img-proxy.mjs` is a development tool and must not be exposed publicly.

## Regenerate the web icons

The artwork comes from the existing vector logo, without changing native icons:

```sh
cd app
flutter test tool/generate_icons.dart --plain-name "generate Capy TV web artwork"
```

This writes opaque 180px Apple touch artwork, 192px/512px install icons,
maskable variants with padding, and a 32px favicon.
