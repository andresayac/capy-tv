// The TV app's data (src/data, src/sync, the guide's worker) alone, in Node, where it reads what
// providers send and what the account keeps: the checks app/test has for the Flutter app's.
//
//   node scripts/data-test.mjs        exits 1 when a check fails (needs src/gen: node scripts/build.mjs)
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import * as esbuild from 'esbuild';

const ROOT = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');

async function load(contents) {
  const built = await esbuild.build({
    stdin: { contents, resolveDir: ROOT, loader: 'ts' },
    bundle: true,
    write: false,
    format: 'esm',
    target: 'node20',
    jsx: 'automatic',
    jsxImportSource: 'preact',
    loader: { '.css': 'empty' },
    define: { __TMDB_KEY__: '"key"' },
    logLevel: 'error',
  });
  return import(`data:text/javascript;base64,${Buffer.from(built.outputFiles[0].text).toString('base64')}`);
}

// What the page has and Node does not. [full] is a key there is no room to write
const store = {};
let full = null;
globalThis.localStorage = {
  getItem: (k) => (k in store ? store[k] : null),
  setItem: (k, v) => {
    if (k === full) throw new Error('QuotaExceededError');
    store[k] = String(v);
  },
  removeItem: (k) => void delete store[k],
};
const element = () => ({ style: {}, classList: { add() {}, toggle() {} }, addEventListener() {}, setAttribute() {}, appendChild() {} });
globalThis.document = { hidden: false, addEventListener() {}, removeEventListener() {}, createElement: element, documentElement: element(), body: element(), querySelector: () => null };
globalThis.window = globalThis;
globalThis.self = globalThis;
globalThis.location = { href: 'http://tv/', search: '' };
globalThis.addEventListener = () => {};

const app = await load(`
  export * from './src/data/m3u'; export { downloadList } from './src/data/lists'; export { stableHash } from './src/data/source';
  export { buildListing, FROM_JSON, Listing } from './src/data/listing'; export { introMarks } from './src/data/intro_marks';
  export { Library, channelRef, movieRef } from './src/data/library'; export { versionKey } from './src/data/titles';
  export { LibraryMigration } from './src/data/move_history'; export { playlistStore, xtreamLink } from './src/data/playlists';
  export { normalizeServer, XtreamSource } from './src/data/xtream'; export { candidatesFor, tasteOf } from './src/data/recommender';
  export { findTrailer, movieTrailer } from './src/data/trailers'; export { trending } from './src/data/trending';
  export { CombinedSource } from './src/data/combined'; export { EpgGuide } from './src/data/epg'; export { SearchQuery, searchGuide } from './src/data/search';
  export { profileStore } from './src/data/profiles'; export { syncService } from './src/sync/service';
  export { startPoint } from './src/screens/details'; export { Surprise } from './src/data/surprise';
  export { castRequest } from './src/sync/cast'; export { SyncClient } from './src/sync/client';
`);

let failed = 0;
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
function check(name, got, want) {
  const ok = same(got, want);
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${ok ? '' : ` got ${JSON.stringify(got)}, not ${JSON.stringify(want)}`}`);
  if (!ok) failed++;
}
const attempt = async (f) => {
  try {
    return await f();
  } catch (e) {
    return String(e);
  }
};

/** One lot of checks: one that throws fails, and the rest still run. */
async function section(f) {
  const thrown = await attempt(f);
  if (thrown !== undefined) check('goes to its end', thrown.slice(0, 200), undefined);
}

// ---- M3U ----------------------------------------------------------------------------------------

await section(async () => {
  // As it was made before, with BigInt: ids, cache keys and what is synced depend on it
  const bigHash = (s) => {
    let h = 0xcbf29ce484222325n;
    for (const b of new TextEncoder().encode(s)) h = ((h ^ BigInt(b)) * 0x100000001b3n) & 0xffffffffffffffffn;
    return h.toString(16).padStart(16, '0');
  };
  const texts = ['', 'a', 'foobar', 'Первый канал', '기생충 🎬', '\ud800'];
  for (let i = 0; i < 2000; i++) texts.push(`http://cdn${i % 7}.example.com/region/${(i * 2654435761) % 4294967296}/ch-${i}/index.m3u8?t=${i}`);
  check('the hash is the same one as ever', texts.filter((s) => app.stableHash(s) !== bigHash(s)), []);
});

await section(async () => {
  const list = `#EXTM3U
#EXTINF:-1 group-title="News" catchup-days="7",Relative
live/news.m3u8
#EXTINF:-1 group-title="constructor",Panel
http://h:80/live/u/p/5.ts
#EXTINF:-1 group-title="Films",Film
http://h:80/movie/u/p/9.mkv
#EXTINF:-1 group-title="XXX",Late
http://h/x.m3u8
#EXTINF:-1,Local
file:///etc/1.ts
#EXTINF:-1,Percent
http://h/2.ts|User-Agent=Player 100%
#EXTINF:-1,Latin
http://h/3.ts|User-Agent=Player%F1
#EXTINF:-1,Escaped
http://h/4.ts|User-Agent=My%20Player`;
  const entries = await attempt(() => app.parseM3u(list, 'http://host/tv/list.m3u'));
  check('a bad %-escape in a line does not lose the list', Array.isArray(entries), true);
  const source = new app.M3uSource(Array.isArray(entries) ? entries : [], [], 'http://host/tv/list.m3u');
  const live = await source.liveChannels();
  check('what is a channel and what a film, and what is hidden', [live.map((c) => c.name), (await source.movies()).map((m) => m.name)], [['Relative', 'Panel', 'Percent', 'Latin', 'Escaped'], ['Film']]);
  check('a group with a name of JavaScript objects', (await source.liveChannels('constructor')).map((c) => c.name), ['Panel']);
  check('the user agents, as they came where they are no escape', ['http://h/2.ts', 'http://h/3.ts', 'http://h/4.ts'].map((u) => source.userAgentFor(u)), ['Player 100%', 'Player%F1', 'My Player']);
  const relative = live[0] || {};
  check('an address relative to the list plays', source.liveUrl(relative), 'http://host/tv/live/news.m3u8');
  check('its id is of the whole address, as in the Flutter app, and one saved before plays too', [relative.id, source.liveUrl({ id: app.stableHash('live/news.m3u8'), url: 'live/news.m3u8' })], [app.stableHash('http://host/tv/live/news.m3u8'), 'http://host/tv/live/news.m3u8']);
  check('a panel stream keeps its number as id, and another its address without the token', [live[1] && live[1].id, app.m3uId('http://h/x.m3u8?token=1')], ['5', app.stableHash('http://h/x.m3u8')]);
  // A big list is read by the worker instead
  let answer = null;
  globalThis.postMessage = (m) => (answer = m);
  await load(`import './src/workers/catalog';`);
  self.onmessage({ data: { id: 1, op: 'm3u', text: list, list: 'http://host/tv/list.m3u' } });
  check('the worker reads the same', same(answer.entries, entries), true);
  check('no days of archive where nothing aired can be asked for', [relative.archiveDays, source.catchupUrl()], [0, null]);
});

await section(async () => {
  // app/test/m3u_test.dart reads the same table
  const table = JSON.parse(fs.readFileSync(path.join(ROOT, '..', 'app', 'test', 'fixtures', 'm3u_ids.json'), 'utf8'));
  const entries = app.parseM3u(table.list.join('\n'), table.url);
  const source = new app.M3uSource(entries, [], table.url);
  const got = {};
  for (const c of await source.liveChannels()) got[c.name] = [c.name, 'live', c.id, c.epgId, c.url];
  for (const m of await source.movies()) got[m.name] = [m.name, 'movie', m.id, null, m.url];
  check('as many entries as in the Flutter app', entries.length, table.entries.length);
  entries.forEach((e, i) => check(`the same as in the Flutter app: ${e.name}`, got[e.name], table.entries[i]));
});

await section(async () => {
  // Saved by a version that hashed each address whole, gave two servers' streams one id and took
  // /movie/hbo/… for a movie; and the list as it comes now
  const source = new app.M3uSource(
    app.parseM3u(
      `#EXTM3U
#EXTINF:-1,Signed
http://cdn/x.m3u8?token=new
#EXTINF:-1,A
http://a/u/p/5.ts
#EXTINF:-1,B
http://b/u/p/5.ts
#EXTINF:-1,HBO
http://cdn/movie/hbo/index.m3u8
#EXTINF:-1,Film
http://a/movie/u/p/5.mkv
#EXTINF:-1,Signed film
http://cdn/film.mp4?token=new
#EXTINF:-1,Relative
live/news.m3u8`,
      'http://host/tv/list.m3u',
    ),
    [],
    'http://host/tv/list.m3u',
  );
  const [signed, a, b, hbo, relative] = (await source.liveChannels()).map(app.channelRef);
  const [film, signedFilm] = (await source.movies()).map(app.movieRef);
  const old = (kind, title, url, id = app.stableHash(url)) => ({ kind, id, title, url });
  const saved = {
    signed: old('live', 'Signed', 'http://cdn/x.m3u8?token=old'),
    b: old('live', 'B', 'http://b/u/p/5.ts', '5'),
    hbo: old('movie', 'HBO', 'http://cdn/movie/hbo/index.m3u8'),
    film: old('movie', 'Film', 'http://a/movie/u/old-password/5.mkv', '5'),
    relative: old('live', 'Relative', 'live/news.m3u8'),
    gone: old('live', 'Gone', 'http://cdn/gone.m3u8'),
  };
  const key = (r) => `${r.kind}:${r.id}`;
  const oldFilm = old('movie', 'Signed film', 'http://cdn/film.mp4?token=old');
  const minutes = (n) => n * 60000;
  const at = Date.now() - minutes(60);
  const stored = {
    favorites: Object.values(saved),
    favAt: Object.fromEntries(Object.values(saved).map((r, i) => [key(r), at - i])),
    history: [{ ref: oldFilm, pos: minutes(20), dur: minutes(90), at }, { ref: saved.hbo, pos: 0, dur: 0, at: at - 1 }],
  };
  const open = (name, list) => {
    const lib = app.Library.load(name, 'main', list);
    lib.merge(stored);
    return lib;
  };
  const lib = open('old-ids', source);
  check('what was saved by the old ids has its heart', [signed, a, b, hbo, film, signedFilm, relative].map((r) => lib.isFavorite(r)), [true, false, true, true, true, false, true]);
  check('and is where it belongs, with the id it has now', [lib.favorites('live').map(key), lib.favorites('movie').map(key)], [[signed, b, hbo, relative, saved.gone].map(key), [key(film)]]);
  check('progress is found again', [lib.entry(signedFilm).pos, lib.continueWatching.map((h) => key(h.ref)), lib.recent('live').map(key)], [minutes(20), [key(signedFilm)], [key(hbo)]]);
  check('it plays at the address of now', [source.liveUrl({ ...saved.signed }), source.movieUrl({ ...saved.film }), source.liveUrl({ ...saved.b }), source.liveUrl({ ...saved.gone })], ['http://cdn/x.m3u8?token=new', 'http://a/movie/u/p/5.mkv', 'http://b/u/p/5.ts', 'http://cdn/gone.m3u8']);
  // An older TV, which knows nothing of this, on the same account
  const before = open('old-tv');
  check('nothing stored changes by it being read', JSON.stringify(lib.toJson()), JSON.stringify(before.toJson()));
  const talk = () => {
    before.merge(JSON.parse(JSON.stringify(lib.toJson())));
    lib.merge(JSON.parse(JSON.stringify(before.toJson())));
    return JSON.stringify(lib.toJson()) === JSON.stringify(before.toJson());
  };
  lib.toggleFavorite(signed);
  check('taken off here, it is off there too, and the two agree', [lib.isFavorite(signed), talk(), before.isFavorite(saved.signed), lib.isFavorite(signed)], [false, true, false, false]);
  lib.toggleFavorite(a);
  check('a channel added whose id another was saved with takes no heart from it', [talk(), lib.isFavorite(a), lib.isFavorite(b), before.favorites('live').map((r) => r.title).slice(0, 1)], [true, true, true, ['A']]);
  lib.record(signedFilm, minutes(30), minutes(90));
  check('watched on here, it is once in the history, where it was left', [talk(), lib.entry(signedFilm).pos, lib.continueWatching.length], [true, minutes(30), 1]);
  before.record(oldFilm, minutes(40), minutes(90));
  check('and on there, from there', [talk(), lib.entry(signedFilm).pos, lib.continueWatching.length], [true, minutes(40), 1]);
  lib.forget(lib.continueWatching[0].ref);
  check('off Continue watching on both', [talk(), lib.continueWatching.length, before.continueWatching.length], [true, 0, 0]);
  // Two films of one id: the progress of the first is not lost to the second
  const films = new app.M3uSource(app.parseM3u('#EXTM3U\n#EXTINF:-1,A\nhttp://a/movie/u/p/7.mkv\n#EXTINF:-1,B\nhttp://b/movie/u/p/7.mkv'));
  const [fa, fb] = (await films.movies()).map(app.movieRef);
  const two = app.Library.load('two-films', 'main', films);
  two.merge({ history: [{ ref: { ...fb, id: '7' }, pos: minutes(20), dur: minutes(90), at }] });
  two.record(fa, minutes(5), minutes(90));
  check('two films of one id keep their own progress', [two.entry(fa).pos, two.entry(fb).pos, two.history.length], [minutes(5), minutes(20), 2]);
  // In a combined list, by its part
  const all = new app.CombinedSource([null, { name: 'List', source }]);
  const joined = app.Library.load('joined', 'main', all);
  joined.merge({ favorites: [{ ...saved.signed, id: `1~${saved.signed.id}` }, { ...saved.b, id: '0~5' }], favAt: {} });
  const live = (await all.liveChannels()).map(app.channelRef);
  check('in a combined list too', live.map((r) => joined.isFavorite(r)), [true, false, false, false, false]);
});

await section(async () => {
  // The guide of a channel and its twin an hour later, by its id and by its name
  const source = new app.M3uSource(
    app.parseM3u(
      `#EXTM3U
#EXTINF:-1 tvg-id="itv1.uk",ITV1
http://uk/1.m3u8
#EXTINF:-1 tvg-id="itv1.uk" tvg-shift="1",ITV1 +1
http://uk/2.m3u8
#EXTINF:-1 tvg-id="wrong",Dave
http://uk/3.m3u8
#EXTINF:-1 tvg-id="wrong" tvg-shift="-1",Dave early
http://uk/4.m3u8
#EXTINF:-1 tvg-id="101",Number
http://uk/5.m3u8
#EXTINF:-1 tvg-id="101" tvg-shift="2",Number +2
http://uk/6.m3u8`,
    ),
  );
  const hour = 3600000;
  const guide = new app.EpgGuide({ 'itv1.uk': [[0, hour, 'News', '']], dave: [[0, hour, 'Comedy', '']], 101: [[0, hour, 'Film', '']] }, { 'itv1.uk': 'http://logo' }, [['itv1.uk', 'itv1'], ['dave', 'dave'], ['101', 'number']]);
  const starts = (g, live) => live.map((c) => g.forChannel(c.epgId).map((e) => e.start.getTime() / hour)[0]);
  const live = await source.liveChannels();
  const matched = await guide.matched(source.guideChannels());
  check("a channel's tvg-shift moves its times, not its twin's", starts(matched, live), [0, 1, 0, -1, 0, 2]);
  check('and both have the logo', live.slice(0, 2).map((c) => matched.iconOf(c.epgId)), ['http://logo', 'http://logo']);
  check('without the names of the guide too', starts(await new app.EpgGuide({ 'itv1.uk': [[0, hour, 'News', '']] }, {}).matched(source.guideChannels()), live.slice(0, 2)), [0, 1]);
  source.guide = async () => matched;
  const all = new app.CombinedSource([{ name: 'UK', source }, { name: 'Other', source }]);
  const guides = await all.guide();
  check('nor in a combined list', starts(guides, await all.liveChannels()), [0, 1, 0, -1, 0, 2, 0, 1, 0, -1, 0, 2]);
  const twin = app.channelRef(live[1]);
  check('the shift is not saved', twin.epg, 'itv1.uk');
  const lib = app.Library.load('shift', 'main', source);
  lib.toggleFavorite(twin);
  check('and a favorite has its own times all the same', [lib.toJson().favorites[0].epg, starts(matched, lib.favorites('live').map((r) => ({ epgId: r.epg })))], ['itv1.uk', [1]]);
});

await section(async () => {
  // The provider's text in pieces, the first ending at any of its bytes
  const read = (bytes, cut) => {
    globalThis.fetch = async () =>
      new Response(new ReadableStream({
        start(c) {
          c.enqueue(bytes.slice(0, cut));
          c.enqueue(bytes.slice(cut));
          c.close();
        },
      }));
    return app.downloadList('http://h/list.m3u', 5000);
  };
  const russian = '#EXTM3U\n' + '#EXTINF:-1,Первый канал\nhttp://h/1.ts\n'.repeat(4);
  const bytes = new TextEncoder().encode(russian);
  let garbled = 0;
  for (let cut = 1; cut < bytes.length; cut++) if ((await read(bytes, cut)) !== russian) garbled++;
  check('UTF-8 cut inside a letter is still UTF-8', garbled, 0);
  const big = '#EXTM3U\n' + '#EXTINF:-1,Первый канал\nhttp://h/1.ts\n'.repeat(2000);
  let wrong = 0;
  const all = new TextEncoder().encode(big);
  for (let cut = (64 << 10) - 4; cut < (64 << 10) + 4; cut++) if ((await read(all, cut)) !== big) wrong++;
  check('and with a first piece of 64 KB', wrong, 0);
  const latin = Uint8Array.from('#EXTM3U\n#EXTINF:-1,Espa\xf1a\nhttp://h/1.ts\n', (c) => c.charCodeAt(0));
  let lost = 0;
  for (let cut = 1; cut < latin.length; cut++) if (!(await read(latin, cut)).includes('España')) lost++;
  check('Latin-1 is still read as such, wherever it is cut', lost, 0);
});

// ---- Xtream -------------------------------------------------------------------------------------

await section(async () => {
  const { FROM_JSON, Listing, buildListing } = app;
  const raw = [
    { stream_id: 1, name: 'One', category_id: ['7', '9'] },
    { stream_id: 2, name: 'Two', category_id: '9', category_ids: [9, 12] },
  ];
  for (const kind of ['live', 'movie', 'series']) {
    const data = buildListing(raw, FROM_JSON[kind]);
    check(`category_id as a list (${kind})`, [data.categoriesOf, data.items.map((x) => x.categoryId)], [[['7', '9'], ['9', '12']], ['7', '9']]);
    check('and a title is hidden with its category', new Listing(data).only(undefined, { 7: true }).map((x) => x.name), ['Two']);
  }
});

await section(async () => {
  const link = (u) => (app.xtreamLink(u) || {}).server;
  check("a provider's link keeps the panel's folder", ['get', 'player_api', 'xmltv'].map((f) => link(`http://host:8080/panel/${f}.php?username=u&password=p`)), Array(3).fill('http://host:8080/panel'));
  check('and one with none has none', [link('http://host:8080/get.php?username=u&password=p'), link('http://host/live/u/p/1.ts')], ['http://host:8080', 'http://host']);
  check('the server without the file asked of it', app.normalizeServer('http://h/panel/xmltv.php'), 'http://h/panel');
});

await section(async () => {
  const source = new app.XtreamSource('http://h', 'u', 'p', 'ts');
  source.serverUtcOffset = 0;
  const length = (start, minutes) => source.catchupUrl({ id: '7', name: 'n', archiveDays: 3 }, new Date(start), minutes).split('/')[6];
  check('catch-up goes to the end of the programme', [length('2026-12-01T20:00:40Z', 30 + 10 / 60), length('2026-12-01T20:00:00Z', 30), length('2026-12-01T20:00:10Z', 0.4)], ['31', '30', '1']);
});

// ---- Titles -------------------------------------------------------------------------------------

await section(async () => {
  const k = app.versionKey;
  check('films that end in a year are not copies of one another', [k('Fear Street: 1994', 2021), k('Fear Street: 1978', 2021), k('Wonder Woman 1984 (2020)')], ['fear street 1994|2021', 'fear street 1978|2021', 'wonder woman 1984|2020']);
  check('a year after the title is still its year', [k('No Way Home.2022', 2022), k('No Way Home.2022', 2021), k('No Way Home.2022'), k('No Way Home 2021 (2022)')], ['no way home|2022', 'no way home|2021', 'no way home|2022', 'no way home|2022']);
});

await section(async () => {
  const marks = app.introMarks;
  const intro = { start: 60000, end: 150000 };
  marks.save('기생충', intro);
  check('an intro marked for a Korean series is not a Russian one\'s', [marks.of('기생충'), marks.of('Бригада')], [intro, null]);
  marks.save('Dark', intro);
  check('in Latin letters, under the key it always had', store['intro/dark'], JSON.stringify(intro));
  store['intro/24'] = JSON.stringify(intro); // kept before for "Россия 24", by its Latin letters
  check('one kept before still answers', marks.of('Россия 24'), intro);
  marks.save('Россия 24', { start: null, end: null });
  check('and is gone once taken off', [marks.of('Россия 24'), marks.of('24')], [null, intro]);
  store['intro/'] = JSON.stringify(intro); // what all titles without Latin letters shared
  marks.save('***', intro);
  check('nothing for a title of symbols, nor from the mark shared before', [marks.of('***'), marks.of('Бригада')], [null, null]);
});

await section(async () => {
  const lib = app.Library.load('copies', 'main');
  const latino = { kind: 'movie', id: 'lat', title: 'Heat - Latino (1995)', year: 1995 };
  const uhd = { kind: 'movie', id: '4k', title: 'Heat [4K]', year: 1995 };
  const remake = { kind: 'movie', id: 'new', title: 'Heat', year: 2026 };
  lib.toggleFavorite(uhd);
  check('My list goes by title', [lib.isFavorite(latino), lib.isFavorite(remake)], [true, false]);
  lib.toggleFavorite(latino);
  check('taken out from another copy, by its own marker', [lib.favorites('movie').length, Object.keys(lib.toJson().unfav)], [0, ['movie:4k']]);
  const both = app.Library.load('both', 'main');
  both.merge({ favorites: [uhd, latino, remake], favAt: { 'movie:4k': 1, 'movie:lat': 2, 'movie:new': 3 } });
  both.toggleFavorite(latino);
  check('and both copies, where each was added before', [both.isFavorite(uhd), both.favorites('movie').map((f) => f.id)], [false, ['new']]);
  lib.record(latino, 20 * 60000, 100 * 60000);
  check('a copy goes on where another was left', [lib.entry(uhd) && lib.entry(uhd).pos, lib.entry(remake) || null], [20 * 60000, null]);
  lib.record(uhd, 30 * 60000, 100 * 60000);
  lib.record({ kind: 'movie', id: 's1', title: '***' }, 60000, 600000);
  lib.record({ kind: 'movie', id: 's2', title: '###' }, 60000, 600000);
  check('Continue watching has it once; titles of symbols are each their own', lib.continueWatching.map((h) => h.ref.id), ['s2', 's1', '4k']);
  lib.forget(latino);
  check('and off it goes in every copy', [lib.continueWatching.map((h) => h.ref.id), Object.keys(lib.toJson().forgot)], [['s2', 's1'], ['movie:4k', 'movie:lat']]);
  const episode = (series, id, n) => ({ kind: 'episode', id, title: `Part ${n}`, seriesId: series, seriesTitle: 'Show', season: 1, number: n });
  lib.record(episode('a', 'a1', 1), 7 * 60000, 40 * 60000);
  check('an episode in another copy of its series too', [lib.entry(episode('b', 'b1', 1)).pos, lib.entry(episode('b', 'b2', 2)) || null], [7 * 60000, null]);
  const other = { series: { id: 'b', name: 'Show [4K]' }, seasons: [{ number: 1, episodes: [1, 2].map((n) => ({ id: `b${n}`, season: 1, number: n, title: '', extension: 'mp4' })) }], seasonInfo: {} };
  check('and its page starts there', app.startPoint(other, lib).map((x) => x.id || x), ['b1', true]);
  lib.record(episode('a', 'a1', 1), 40 * 60000, 40 * 60000);
  check('or at the next one, once that is finished', app.startPoint(other, lib).map((x) => x.id || x), ['b2', false]);
  lib.record(episode('a', 'a2', 2), 7 * 60000, 40 * 60000);
  lib.forget(episode('b', 'b9', 9));
  check('and it is taken off with the series', lib.continueWatching.map((h) => h.ref.id), ['s2', 's1']);
  const live = { kind: 'live', id: '1', title: 'News' };
  lib.toggleFavorite(live);
  check('a channel is only itself', lib.isFavorite({ ...live, id: '2' }), false);
});

await section(async () => {
  const find = async (title, names) => {
    const catalog = { movies: [{ id: 'm', name: '[4K]', extension: 'mp4' }], series: [], live: names.map((name, i) => ({ id: `n${i}`, name, archiveDays: 0 })) };
    const migration = new app.LibraryMigration({}, catalog);
    const found = await migration.find({ kind: 'live', id: 'x', title });
    return [found && found.title, await migration.find({ kind: 'movie', id: 'y', title: '[HD]' })];
  };
  check('a channel in any script is found in another provider', await find('Первый канал', ['Первый канал']), ['Первый канал', null]);
  check('and not one that shares only its number', await find('Россия 24', ['24', 'Россия 24']), ['Россия 24', null]);
});

await section(async () => {
  const history = [{ ref: { kind: 'movie', id: '1', title: 'XXX Night' }, pos: 95, dur: 100, at: 1 }, { ref: { kind: 'movie', id: '2', title: 'Heat' }, pos: 95, dur: 100, at: 1 }];
  const library = { history, favorites: (k) => (k === 'movie' ? [{ kind: 'movie', id: '3', title: 'Porn Stars' }, { kind: 'movie', id: '4', title: 'Alien' }] : []) };
  const taste = app.tasteOf(library);
  check('titles for adults are not told to the model', [taste.watched, taste.listed], [['Heat'], ['Alien']]);
  const film = (id, name, more) => ({ id, name, extension: 'mp4', ...more });
  const data = { movies: [], series: [], topSeries: [{ id: 's', name: 'Late', genre: 'Adult' }], newReleases: [], recentSeries: [], topMovies: [film('5', 'XXX Other'), film('6', 'Rated', { ageRating: 'R' }), film('7', 'Genre', { genre: 'Adultos' }), film('8', 'Constructor'), film('9', 'Up')] };
  check('nor offered by it', app.candidatesFor(data, taste).map((x) => x.name), ['Constructor', 'Up']);
  const street = (n, id) => film(id, `Fear Street: ${n}`, { year: 2021, poster: 'p' });
  const seen = { history: [{ ref: { kind: 'movie', id: 'f1', title: 'Fear Street: 1994', year: 2021 }, pos: 95, dur: 100, at: 1 }], favorites: () => [] };
  const films = [street(1994, 'f1'), street(1978, 'f2')];
  check('one watched whose title ends in a year is known, and the next of them is not', app.candidatesFor({ ...data, topSeries: [], topMovies: films }, app.tasteOf(seen)).map((x) => x.id), ['f2']);
  const surprise = new app.Surprise({ ...data, recentMovies: films, recentSeries: [] }, seen);
  check('for a surprise too', [surprise.next('laugh', false), surprise.next('laugh', false)].map((x) => x && x.id), ['f2', null]);
});

await section(async () => {
  const film = { id: '1', name: 'Constructor', extension: 'mp4' };
  const show = { id: '2', name: 'Constructor' };
  app.trending.items = [{ series: false, tmdbId: 1, title: 'Constructor', originalTitle: 'Constructor' }, { series: true, tmdbId: 2, title: 'toString', originalTitle: 'toString' }];
  check('a title called Constructor', await attempt(() => app.trending.available({ movies: [film], series: [show] }).map((x) => x.item.id)), ['1']);
  const now = Date.now();
  const guide = new app.EpgGuide({ c: [[now - 60000, now + 60000, 'constructor', '']] }, {});
  const found = (q) => app.searchGuide(guide, [{ id: '1', name: 'C', epgId: 'c', archiveDays: 0 }], new app.SearchQuery(q)).length;
  check('a programme called so is found by its name alone', [found('zebra'), found('constructor')], [0, 1]);
});

await section(async () => {
  const source = (trailer) => ({ movieDetail: async (m) => ({ ...m, trailer }) });
  const film = { id: '2045', name: 'A', extension: 'mp4', year: 2019 };
  const [a, b] = [source('AAAAAAAAAAA'), source('BBBBBBBBBBB')];
  check("each provider's film has its own trailer", [await app.movieTrailer(a, film), await app.movieTrailer(b, film)], ['AAAAAAAAAAA', 'BBBBBBBBBBB']);
  // TMDB, with a different video for each title looked for
  const searched = [];
  let down = false;
  globalThis.fetch = async (url) => {
    if (down) throw new Error('down');
    const u = new URL(url);
    const title = u.searchParams.get('query');
    if (title === null) return Response.json({ results: [{ site: 'YouTube', type: 'Trailer', official: true, key: `video ${/\/movie\/(\d+)/.exec(u.pathname)[1]}` }] });
    if (searched.indexOf(title) < 0) searched.push(title);
    return Response.json({ results: [{ id: searched.indexOf(title), title }] });
  };
  const trailer = (title) => app.findTrailer({ series: false, title, year: 2019 });
  check('two Korean films of a year are two', [await trailer('기생충 (2019)'), await trailer('엑시트 (2019)')], ['video 0', 'video 1']);
  const street = (n) => app.findTrailer({ series: false, title: `Fear Street: ${n}`, year: 2021 });
  check('and two films that end in a year', [await street(1994), await street(1978)], ['video 2', 'video 3']);
  const plain = {};
  down = true;
  const before = await app.movieTrailer(plain, { ...film, name: 'Alien' });
  down = false;
  check('one not found because TMDB failed is looked for again', [before, await app.movieTrailer(plain, { ...film, name: 'Alien' })], [null, 'video 4']);
});

// ---- The guide's worker -------------------------------------------------------------------------

await section(async () => {
  // Sorting as V8 did before 7.0 (Chromium 69): equal ones in any order, here the last first
  const real = Array.prototype.sort;
  const unstable = function (by) {
    return real.call(this.reverse(), by);
  };
  let answer = null;
  globalThis.postMessage = (m) => (answer = m);
  await load(`import './src/workers/xmltv';`);
  const stamp = (ms) => new Date(ms).toISOString().replace(/[-:T]/g, '').slice(0, 14) + ' +0000';
  const hour = 3600000;
  const from = Math.floor(Date.now() / hour) * hour;
  const programmes = (who) => Array.from({ length: 12 }, (_, i) => `<programme start="${stamp(from + i * hour)}" stop="${stamp(from + (i + 1) * hour)}" channel="c"><title>${who} ${i}</title></programme>`).join('');
  const tell = (m) => self.onmessage({ data: { id: 1, ...m } });
  tell({ op: 'start' });
  tell({ op: 'chunk', bytes: new TextEncoder().encode(`<tv>${programmes('First')}${programmes('Second')}</tv>`) });
  Array.prototype.sort = unstable;
  tell({ op: 'end' });
  Array.prototype.sort = real;
  const kept = JSON.parse(answer.parts[0]).p.c.map((p) => p[2]);
  check('of two programmes at the same time the first in the file stays, whatever the sort', kept, Array.from({ length: 12 }, (_, i) => `First ${i}`));
});

// ---- Sync ---------------------------------------------------------------------------------------

await section(async () => {
  const { syncService: sync, playlistStore, castRequest } = app;
  // The account as the server keeps it, open: no sealing here
  const account = { rev: 1, items: {}, puts: 0, asked: 0 };
  const keys = { open: (_, p) => p, seal: (_, e) => JSON.parse(JSON.stringify(e)), itemId: (k) => k, fingerprint: (x) => `fp:${x}` };
  const client = {
    server: 'http://sync/',
    clockAhead: null,
    items: async (since) => {
      account.asked = since;
      const items = Object.keys(account.items).map((id) => ({ id, ...account.items[id] })).filter((i) => i.rev > since);
      return { at: { rev: account.rev, epoch: 1, generation: account.generation || null }, items: items.sort((a, b) => a.rev - b.rev) };
    },
    put: async (items, base) => {
      if (base !== undefined && base !== account.rev) throw new Error('stale');
      account.puts++;
      account.rev++;
      for (const i of items) account.items[i.id] = { rev: account.rev, payload: i.payload };
      return account.rev;
    },
    devices: async () => [{ id: 'tv', name: 'TV', current: true }],
  };
  // Another device's change
  const elsewhere = (key, envelope) => (account.items[key] = { rev: ++account.rev, payload: envelope && { v: 2, key, ...envelope } });
  const playlist = (name, at, id = 'abc') => elsewhere(`playlist/${id}`, { at, data: { id, name, type: 'xtream', url: 'http://h', username: id, password: 'p' } });
  const names = () => playlistStore.playlists.map((p) => p.name);
  sync.client = client;
  sync.keys = keys;
  const quiet = console.log;
  const run = async () => {
    console.log = () => {}; // what the app notes as it goes
    await sync.syncOnce();
    clearTimeout(sync.debounce);
    clearTimeout(sync.lazy);
    console.log = quiet;
  };
  const restart = () => {
    playlistStore.playlists = JSON.parse(store.playlists || '[]');
  };

  // A playlist there is no room for, joining and once joined
  playlist('First', 1000);
  full = 'playlists';
  await run();
  check('joining with no room for a playlist: not joined, and nothing of it known', [names(), sync.state.joined, sync.state.playlists, account.puts], [[], false, {}, 0]);
  full = null;
  await run();
  check('with room again it joins', [names(), sync.state.joined], [['First'], true]);
  playlist('Second', 2000, 'def');
  playlist('First, renamed', 2000);
  full = 'playlists';
  app.Library.load('abc', 'main').toggleFavorite({ kind: 'live', id: '1', title: 'News' });
  await run();
  check('no room for one that comes: what is here still goes', !!account.items['library/abc'], true);
  restart();
  await run();
  check('and after a restart it was not deleted from the account', ['playlist/abc', 'playlist/def'].map((k) => account.items[k].payload.data && account.items[k].payload.data.name), ['First, renamed', 'Second']);
  full = null;
  await run();
  check('with room again it comes', names(), ['First, renamed', 'Second']);
  const puts = account.puts;
  await run();
  check('and then there is nothing more to say', [account.puts - puts, sync.state.rev === account.rev], [0, true]);

  // Entries of a device with no name (the Flutter app in a browser)
  const seen = { ref: { kind: 'movie', id: '1', title: 'Film' }, pos: 60000, dur: 600000, at: Date.now() - 1000, dev: '' };
  const library = JSON.parse(JSON.stringify(account.items['library/abc'].payload.data));
  elsewhere('library/abc', { data: { ...library, history: [seen] } });
  const sentBefore = account.puts;
  await run();
  await run();
  check("a nameless device's library is taken, and not sent back for ever", [app.Library.load('abc', 'main').history.length, account.puts - sentBefore], [1, 0]);

  // And what a newer version notes that this one does not keep
  const newer = JSON.parse(JSON.stringify(account.items['library/abc'].payload.data));
  newer.history[0].ref.later = 1;
  newer.favorites = newer.favorites.map((f) => ({ ...f, later: 1 }));
  elsewhere('library/abc', { data: newer });
  await run();
  check("nor what a newer version's has besides", account.puts - sentBefore, 0);

  // A profile deleted elsewhere, and changed here since
  app.profileStore.add('Leo');
  const leo = app.profileStore.profiles[1];
  app.Library.load('abc', leo.id).toggleFavorite({ kind: 'live', id: '1', title: 'News' });
  await run();
  const key = `library/abc@${leo.id}`;
  const there = !!(account.items[key] || {}).payload;
  elsewhere(key, null);
  app.profileStore.update({ ...leo, name: 'Leo 2' });
  await run();
  check('a profile that survives its deletion has its library in the account again', [there, !!account.items[key].payload], [true, true]);

  // The server restored from a backup, and written to by others until it was past what this TV had seen
  const copy = (x) => JSON.parse(JSON.stringify(x));
  const m3u = (id, name) => ({ id, name, type: 'm3u', url: `http://lists.test/${id}`, username: '', password: '', members: [] });
  account.generation = 'one';
  await run();
  check("the server's first generation is only noted", [account.asked === account.rev, account.puts - sentBefore, sync.state.generation], [true, 2, 'one']);
  playlist('Third', Date.now(), 'ghi');
  await run();
  const backup = copy({ rev: account.rev, items: account.items });
  const had = names();
  playlistStore.add(m3u('new', 'Added since'));
  playlistStore.remove(playlistStore.playlists.filter((p) => p.id === 'ghi')[0]);
  app.Library.load('def', 'main').toggleFavorite({ kind: 'live', id: '7', title: 'Sports' });
  await run();
  const { rev: seenRev } = sync.state;
  Object.assign(account, copy(backup), { generation: 'two' });
  const last = { at: Date.now(), data: m3u('late', 'From the phone') };
  elsewhere('playlist/late', last);
  account.rev = seenRev + 10;
  store['sync.state'] = JSON.stringify(sync.state.toJson());
  sync.state = sync.state.constructor.fromJson(store['sync.state']); // the TV was off meanwhile
  await run();
  const inAccount = () => ['ghi', 'new', 'late'].map((id) => (account.items[`playlist/${id}`] || { payload: {} }).payload).map((e) => (e.deleted ? 'deleted' : e.data && e.data.name));
  check('restored: what others wrote since is here, and what was removed is not back', [had.includes('Third'), names()], [true, ['First, renamed', 'Second', 'Added since', 'From the phone']]);
  check('and the server has again what it lost, the removal too', [inAccount(), !!(account.items['library/def'] || {}).payload], [['deleted', 'Added since', 'From the phone'], true]);
  const settled = account.puts;
  await run();
  account.generation = null; // an older server put back for a while, which does not say
  await run();
  account.generation = 'two';
  await run();
  check('once', [account.puts - settled, account.asked === account.rev], [0, true]);

  // A combined playlist that came before one it joins, which is here under an id of its own
  sync.state.ids.def = 'far';
  sync.state.playlists.far = sync.state.playlists.def;
  delete sync.state.playlists.def;
  elsewhere('playlist/both', { at: 5000, data: { ...m3u('both', 'Both'), type: 'combined', url: '', members: ['', 'far', 'abc'] } });
  await run();
  const both = () => playlistStore.playlists.filter((p) => p.id === 'both')[0];
  check('its members are the ones here', both().members, ['', 'def', 'abc']);
  playlistStore.update({ ...both(), members: ['', 'far', 'abc'] }); // as an earlier version left it
  const mending = account.puts;
  await run();
  check('one an earlier version left is put right, and the account keeps its own', [both().members, account.puts - mending, account.items['playlist/both'].payload.data.members], [['', 'def', 'abc'], 0, ['', 'far', 'abc']]);

  // An item that does not open: the rest goes on, and it is asked for again when the app starts
  const open = keys.open;
  let broken = true;
  keys.open = (id, p) => {
    if (broken && id === 'playlist/odd') throw new Error('does not open');
    return p;
  };
  elsewhere('playlist/odd', { at: 6000, data: m3u('odd', 'Odd') });
  const oddRev = account.rev;
  elsewhere('playlist/even', { at: 6000, data: m3u('even', 'Even') });
  await run();
  await run();
  check('the rest comes, and it is not asked for at every sync', [names().slice(-1), sync._status, account.asked, sync.state.unread], [['Even'], 'synced', oddRev + 1, oddRev - 1]);
  const start = async () => {
    sync.state = sync.state.constructor.fromJson(JSON.stringify(sync.state.toJson()));
    sync.connect = sync.poll = () => {};
    console.log = () => {};
    await sync.begin();
    clearTimeout(sync.debounce);
    clearTimeout(sync.lazy);
    console.log = quiet;
  };
  client.aiModel = async () => null;
  // Played just before the app was closed: noted as played only while it is open
  let played = 0;
  castRequest.listen(() => played++);
  account.items['cast/tv'] = { rev: ++account.rev, payload: { v: 'cast-1', key: 'cast/tv', at: Date.now(), nonce: 'once', data: { playlist: 'abc', ref: { kind: 'live', id: '1', title: 'News' }, position: 0, from: 'Phone' } } };
  await run();
  sync.castLast = null;
  await start();
  check('a request played before is not played again with it', played, 1);
  check('at the next start it is, still damaged', [account.asked, sync.state.unread, names().includes('Odd')], [oddRev - 1, oddRev - 1, false]);
  broken = false;
  await start();
  check('and once it opens, it is here', [names().includes('Odd'), sync.state.unread, sync.state.rev === account.rev], [true, null, true]);
  keys.open = open;

  // "Send to", from devices whose clocks differ
  const minute = 60000;
  let n = 0;
  castRequest.listen(() => n++);
  const send = async (at, nonce) => {
    n = 0;
    castRequest.clear();
    await sync.applyCast({ v: 'cast-1', key: 'cast/tv', at, ...(nonce ? { nonce } : {}), data: { playlist: 'abc', ref: { kind: 'live', id: '1', title: 'News' }, position: 0, from: 'Phone' } });
    return n;
  };
  const now = Date.now();
  check('a request is played once', [await send(now, 'a'), await send(now, 'a'), await send(now, 'b')], [1, 0, 1]);
  check('one from an older version too', [await send(now + 1), await send(now + 1), await send(now + 2)], [1, 0, 1]);
  check('after one from a clock ahead, those of the others still play', [await send(now + 10 * minute), await send(now + 3), await send(now, 'c')], [1, 1, 1]);
  check('an old one is not', [await send(now - 3 * minute, 'd'), await send(now - 3 * minute)], [0, 0]);
  client.clockAhead = -3 * minute; // this TV's clock is three minutes ahead
  check("a TV with its clock ahead plays what was just sent, in the server's time", await send(now - 3 * minute, 'e'), 1);
  check("and it is as recent by the TV's own clock", Math.abs(Date.now() - castRequest.value.at) < 5000, true);
  check('and not what is old', await send(now - 6 * minute, 'f'), 0);
  client.clockAhead = 3 * minute; // the server's clock is the one that is wrong
  check("one from an older version, stamped in its device's time, still plays", [await send(now - 1000), await send(now - 1000, 'g')], [1, 0]);

  globalThis.fetch = async () => new Response('{"devices":[]}', { headers: { date: new Date(Date.now() + 5 * minute).toUTCString() } });
  const real = new app.SyncClient('http://sync/');
  await real.devices();
  check("the server's clock is taken from its answers", Math.abs(real.clockAhead - 5 * minute) < 2000, true);
});

await section(async () => {
  // Joining an account whose combined playlist was written before the provider it joins, which this
  // TV has already under another id
  const { syncService: sync, playlistStore } = app;
  const p = (id, name, more) => ({ id, name, type: 'xtream', url: 'http://p.test', username: 'a', password: 'pw', members: [], ...more });
  const item = (id, data) => ({ id: `playlist/${id}`, payload: { v: 2, key: `playlist/${id}`, at: 1000, data }, rev: 1 });
  const items = [
    item('y1', p('y1', 'Free', { type: 'm3u', url: 'http://lists.test/free', username: '', password: '' })),
    item('c', p('c', 'Both', { type: 'combined', url: '', username: '', password: '', members: ['x1', 'y1'] })),
    item('x1', p('x1', 'Provider')),
  ];
  playlistStore.playlists = [p('old', 'Mine')];
  sync.state = new sync.state.constructor();
  const mended = playlistStore.update;
  let updates = 0;
  playlistStore.update = function (x) {
    if (x.id === 'c') updates++;
    mended.call(this, x);
  };
  await sync.pull({ items: async () => ({ at: { rev: 3, epoch: 9, generation: 'one' }, items }) }, sync.keys);
  delete playlistStore.update;
  check('a combined playlist joins the provider as it is here, whichever came last', [playlistStore.playlists.filter((x) => x.id === 'c').map((x) => x.members), updates, sync.state.ids], [[['old', 'y1']], 0, { old: 'x1' }]);
});

if (failed) {
  console.log(`${failed} failed`);
  process.exit(1);
}
console.log('all passed');
process.exit(0);
