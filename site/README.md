# Capy TV site

The project's public page, built with [Astro](https://astro.build) as plain static files. English
is at `/` and Spanish at `/es/`; every text lives in `src/i18n/*.json`, one file per language.

```sh
npm install
npm run dev       # http://localhost:4321
npm run build     # dist/, ready for any static host
```

`SITE_URL=https://your.domain npm run build` adds the canonical link once the site has a domain,
and `BASE_PATH=/some/path` builds it to live under that path instead of a domain's root. The
GitHub address the page links to is in `src/config.ts`.

It is published at <https://andresayac.github.io/capy-tv/> by `.github/workflows/site.yml`, on
each change to `site/` on `main`; a pull request that changes it is only built.

`package.json` overrides `css-what` to 8.1.0, which fixes three advisories (GHSA-4x64-245j-54h4,
GHSA-2xp8-p559-r942 and GHSA-9j36-46c5-8qff) that 7.0.0, the one svgo 4.1.0 asks for through
Astro, has. Its only breaking change is being ESM-only, which svgo and css-select load either way
on Node 20.19 or later; the built site and svgo's output were the same with both. Take the override
out once svgo and css-select ask for css-what 8 themselves (`npm view svgo dependencies`).

It also overrides `domutils` to 4.1.0 or later, which fixes two more (GHSA-67qx-9g9r-35qr and
GHSA-qx47-vpjg-465w) that 3.2.2, the one css-select 6 brings, has. It too needs Node 20.19 or later,
and the built site and svgo's output were the same with both. Take it out once svgo asks for
css-select 7, which asks for domutils 4 itself.

## Screenshots and posters

The page only shows made-up content, never a real provider's or a studio's artwork. `demo/` holds
a catalog of invented movies, series and channels, its artwork, and a pretend Xtream panel that
serves it on this computer. To take the app's screenshots again after changing its screens:

```sh
npm run demo:art        # needs Edge and access to Google Fonts; also redraws src/assets/posters
npm run demo:provider   # leave it running

cd ../app
SITE_SHOTS=1 flutter test test/site_shots_test.dart   # writes src/assets/shots/{en,es}
```
