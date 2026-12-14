# movi

The browser build plays files (films, episodes) with [movi-player](https://github.com/mrujjwalg/movi-player):
FFmpeg compiled to WebAssembly reads the container and the browser's WebCodecs decode, so MKV,
AC-3/E-AC-3 sound, several languages and HEVC play where a plain `<video>` cannot. It also plays
the live channels whose picture the `<video>` cannot show (MPEG-2): their endless `.ts`, decoded in
software (see [docs/player.md](../../../docs/player.md#a-channel-with-sound-and-no-picture)).

| File | What it is |
|---|---|
| `element.js` | movi-player built from [PR #40](https://github.com/MrUjjwalG/movi-player/pull/40) (live channels served as one endless `.ts`), on its `develop` branch after 0.4.1: commit `8b2608a` of `andresayac/movi-player`, branch `live-ts-streams` |
| `movi.wasm` | movi-player 0.4.1, unchanged from the npm package's `dist/`: the engine is the same in that build |
| `LICENSE` | movi-player's licence (Apache-2.0) with its third-party notices (FFmpeg as LGPL, dav1d) |
| `capy-movi.js` | Ours: the host the Dart side talks to (`lib/player/movi_player_web.dart`), the HEVC label fix, the MPEG-2 picture's shape and the hardware → software guard |

Once a movi-player release has live `.ts` channels, go back to the npm package: install it in an
empty folder (`npm install movi-player@<version>`), copy `node_modules/movi-player/dist/element.js`,
`dist/movi.wasm` and `LICENSE` here, and fix the first row above.

Until then, to rebuild `element.js`: clone the branch, put the npm 0.4.1 package's
`dist/wasm/external/` into the clone's `dist/wasm/external/` (the engine, which `build:ts` checks
for and does not build), run `npm ci` and `npm run build:ts`, and copy `dist/element.js` here.

Either way, play an H.264 film, a 10-bit HEVC one, an HLS channel and an MPEG-2 channel (sound
and no picture in the `<video>`) in the browser build before committing.
