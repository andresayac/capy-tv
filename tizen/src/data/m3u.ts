// M3U playlists (app/lib/data/m3u.dart): live channels grouped by group-title.
import { cacheAge, readCache, writeCache } from './cache';
import { EpgGuide, GuideChannel, loadXmltv, parseTvgShift } from './epg';
import { downloadList, holdRefresh, ListImport, listImports, refreshInBackground, releaseRefresh } from './lists';
import { addressOf, identified, groupOf, isPlaylist, m3uGuideUrls, m3uHash, M3uEntry, M3uEntryCounter, parseM3u, perGroup } from './m3u_parse';
import { isKidsCategory } from './kids';
import { Episode, Movie, Series, SeriesDetail } from './models';
import { BIG, offThread } from './parsing';
import { Category, ContentSource, EpgEntry, ListedAs, LiveChannel, SourceException, stableHash } from './source';

export { m3uGuideUrl, m3uGuideUrls, m3uId, parseM3u } from './m3u_parse';
export type { M3uEntry } from './m3u_parse';

const kidsGroup = perGroup(isKidsCategory);

/** The groups of [list] in their first order, as categories. */
function groups(list: M3uEntry[]): Category[] {
  const seen = new Set<string>();
  const out: Category[] = [];
  for (const e of list) {
    const g = groupOf(e);
    if (!seen.has(g)) {
      seen.add(g);
      out.push({ id: g, name: g });
    }
  }
  return out;
}

/** Playlists younger than this are read from the cache instead of downloaded again. */
const FRESH = 6 * 60 * 60 * 1000;

/** How long the server may take to answer, and to send each piece of the playlist. */
const WAIT = 60000;

/** A new copy of the playlist at [url] for [key], [before] long now, in the background (see refreshInBackground). */
function refreshLater(url: string, key: string, before: number): void {
  refreshInBackground(key, async (giveWay) => {
    const text = await downloadList(url, WAIT, { giveWay });
    // A playlist has no end to look for: sent with no size and cut short, or an "account expired"
    // of one entry, it reads as a whole one. Much less than there was waits for an update
    return text.length >= before / 2 && isPlaylist(text) ? text : null;
  });
}

export class M3uSource implements ContentSource {
  hideAdult = true; // whoever forgets to say hides too much, not too little
  kidsOnly = false;
  private userAgents: Record<string, string> | null = null;

  /** Its guides downloaded whatever the copies on the TV ("Update list"). */
  refetchGuide = false;
  notUpdated = false;
  /**
   * Minutes its guides' times move besides each channel's tvg-shift: the playlist's guideShift, set
   * on the phone for a guide on the wrong clock.
   */
  guideShift = 0;

  /** [url]: where the list came from, for what was saved with an address relative to it. */
  constructor(readonly entries: M3uEntry[], readonly guideUrls: string[] = [], private url?: string) {}

  /**
   * Downloads and parses the playlist at [url]. With [cached], a copy younger than FRESH is read
   * from the TV instead; an older one too, at once, while a new one comes in the background for
   * the next time, and it still does when the download fails. Without it the TV's copy is neither
   * read nor written. With [checking] (saving a playlist checks it for real) the download must
   * work, and what it brings is kept for when the playlist first opens.
   */
  static async load(url: string, cached = true, refetch = false, checking = false): Promise<M3uSource> {
    const item = listImports.start('playlist');
    try {
      const source = await M3uSource.bring(url.trim(), cached, item, refetch || checking, checking);
      source.refetchGuide = refetch;
      item.finish(source.entries.length);
      return source;
    } catch (e) {
      item.fail();
      throw e;
    }
  }

  private static async bring(url: string, cached: boolean, item: ListImport, refetch = false, checking = false): Promise<M3uSource> {
    const key = `m3u-${stableHash(url)}`;
    const age = cached && !refetch ? await cacheAge(key) : null;
    if (age !== null) {
      const saved = await readCache(key);
      const source = saved && (await M3uSource.parse(saved.text, item, url));
      if (saved && source) {
        if (age >= FRESH) refreshLater(url, key, saved.text.length);
        return source;
      }
    }
    try {
      const source = await M3uSource.fetch(url, key, cached, item);
      if (!source) throw new SourceException('emptyPlaylist');
      return source;
    } catch (e) {
      const saved = cached && !checking && e instanceof SourceException ? await readCache(key) : null;
      const last = saved && (await M3uSource.parse(saved.text, item, url));
      if (!last) throw e;
      last.notUpdated = refetch;
      return last; // unreachable now, or an answer that is no playlist: the last copy will do
    }
  }

  /** The playlist at [url], counted as it comes, and with [keep] kept under [key]. Null when there is nothing in it. */
  private static async fetch(url: string, key: string, keep: boolean, item: ListImport): Promise<M3uSource | null> {
    if (keep) holdRefresh(key); // this one brings it, and someone waits for it
    try {
      const counter = new M3uEntryCounter();
      const text = await downloadList(url, WAIT, {
        onPiece: (piece) => {
          counter.add(piece);
          item.counted(counter.count);
        },
      });
      const source = await M3uSource.parse(text, item, url);
      if (source && keep) writeCache(key, text);
      return source;
    } finally {
      if (keep) releaseRefresh(key);
    }
  }

  /** Big playlists are tens of MB: parsed in the worker. Null when there is nothing in it. */
  private static async parse(text: string, item: ListImport, url: string): Promise<M3uSource | null> {
    let entries: M3uEntry[] | undefined;
    let guide: string[] = [];
    if (text.length > BIG) {
      const reply = await offThread<{ entries?: M3uEntry[]; guideUrls?: string[] }>({ op: 'm3u', text, list: url }, (n, share) => item.reading(n, share)).catch(() => null);
      if (reply && reply.entries) {
        entries = reply.entries;
        guide = reply.guideUrls || [];
      }
    }
    if (!entries) {
      entries = parseM3u(text, url);
      guide = m3uGuideUrls(text);
    }
    if (entries.length) return new M3uSource(entries, guide, url);
    // One channel's HLS address given as the list is that channel, named after its server: its
    // lines are its qualities or pieces
    if (!/^#EXT-X-(TARGETDURATION|STREAM-INF)/m.test(text.slice(0, 65536))) return null;
    const host = /^[a-z][a-z0-9+.-]*:\/\/([^/:?#]+)/i.exec(url);
    return new M3uSource([identified({ name: host ? host[1] : url, url, attrs: {} })], []);
  }

  private shown(e: M3uEntry): boolean {
    return (!this.kidsOnly || kidsGroup(groupOf(e))) && (!this.hideAdult || !e.adult);
  }

  /**
   * The channels and movies shown, by group, worked out once: picking a category went through the
   * whole list each time. Again when what is hidden changes.
   */
  private lists: {
    hidden: string;
    live: M3uEntry[];
    movies: M3uEntry[];
    channels: LiveChannel[];
    channelsIn: Record<string, LiveChannel[]>;
    moviesIn: Record<string, Movie[]>;
    allMovies: Movie[];
  } | null = null;

  private get shownLists() {
    const hidden = `${this.hideAdult}|${this.kidsOnly}`;
    if (this.lists && this.lists.hidden === hidden) return this.lists;
    const live = this.entries.filter((e) => !e.movie && this.shown(e));
    const movies = this.entries.filter((e) => e.movie && this.shown(e));
    const channels: LiveChannel[] = [];
    const channelsIn: Record<string, LiveChannel[]> = Object.create(null); // no "constructor" in it, as {} has
    // A channel's number is the list's (tvg-chno), else its place among all the list's channels,
    // whatever the profile hides
    const place = new Map<M3uEntry, number>();
    let n = 0;
    for (const e of this.entries) if (!e.movie) place.set(e, ++n);
    live.forEach((e) => {
      const chno = parseInt((e.attrs['tvg-chno'] || '').trim(), 10);
      const c: LiveChannel = {
        id: e.id,
        name: e.name,
        number: chno > 0 ? chno : place.get(e) || 0,
        icon: e.attrs['tvg-logo'],
        epgId: e.guideId,
        categoryId: groupOf(e),
        archiveDays: 0, // whatever catchup-days says: catchupUrl has no address for what aired
        url: e.url,
      };
      channels.push(c);
      (channelsIn[c.categoryId!] || (channelsIn[c.categoryId!] = [])).push(c);
    });
    const allMovies: Movie[] = [];
    const moviesIn: Record<string, Movie[]> = Object.create(null);
    for (const e of movies) {
      const m: Movie = { id: e.id, name: e.name, poster: e.attrs['tvg-logo'], categoryId: groupOf(e), url: e.url, extension: 'mp4' };
      allMovies.push(m);
      (moviesIn[groupOf(e)] || (moviesIn[groupOf(e)] = [])).push(m);
    }
    return (this.lists = { hidden, live, movies, channels, channelsIn, moviesIn, allMovies });
  }

  private get live(): M3uEntry[] {
    return this.shownLists.live;
  }

  private get movieEntries(): M3uEntry[] {
    return this.shownLists.movies;
  }

  liveCategories(): Promise<Category[]> {
    return Promise.resolve(groups(this.live));
  }

  movieCategories(): Promise<Category[]> {
    return Promise.resolve(groups(this.movieEntries));
  }

  async movies(categoryId?: string): Promise<Movie[]> {
    const l = this.shownLists;
    return (categoryId === undefined ? l.allMovies : l.moviesIn[categoryId] || []).slice();
  }

  // M3U playlists carry no season structure
  async seriesCategories(): Promise<Category[]> {
    return [];
  }

  async series(): Promise<Series[]> {
    return [];
  }

  async seriesDetail(s: Series): Promise<SeriesDetail> {
    return { series: s, seasons: [], seasonInfo: {} };
  }

  movieUrl(m: Movie): string {
    return this.current('movie', m.id, m.url);
  }

  /**
   * Where the entry [id] is in the list as it is now: one from the library (Continue watching, My
   * list) keeps the address it had, whose token may have expired or whose password changed.
   */
  private current(kind: 'live' | 'movie', id: string, saved?: string): string {
    const e = this.entryOf(kind, id, saved);
    return e ? e.url : saved || '';
  }

  /**
   * What the item saved as [r] goes by in the list now. Its id may be from a version that hashed the
   * address whole, or took one relative to the list as it was written, or gave two servers' streams
   * the same one; and what that version took for a movie may be a channel.
   */
  listed(r: { kind: string; id: string; url?: string }): ListedAs | undefined {
    if (r.kind !== 'live' && r.kind !== 'movie') return undefined;
    const e = this.entryOf(r.kind, r.id, r.url);
    return e && (e.movie ? { kind: 'movie', id: e.id } : { kind: 'live', id: e.id, epgId: e.guideId });
  }

  /**
   * The entry saved with [id] and the address [saved]. By the address first, whole or without its
   * token: of two entries that share an id each is its own. Then by the id, among those of its [kind],
   * as a panel's channels and movies may have the same numbers.
   */
  private entryOf(kind: 'live' | 'movie', id: string, saved?: string): M3uEntry | undefined {
    const { urls, live, movie } = this.places || (this.places = this.findPlaces());
    // As it is, before anything else is looked at: every channel of the list is asked for as one plays
    const same = saved && urls.get(saved);
    if (same) return same;
    const url = saved && (addressOf(saved, this.url) || saved);
    if (url) {
      const whole = urls.get(url);
      if (whole) return whole;
      const hash = m3uHash(url);
      const steady = live.get(hash) || movie.get(hash);
      if (steady) return steady;
    }
    return (kind === 'live' ? live : movie).get(id);
  }

  private findPlaces() {
    const urls = new Map<string, M3uEntry>();
    const live = new Map<string, M3uEntry>();
    const movie = new Map<string, M3uEntry>();
    for (const e of this.entries) {
      if (!urls.has(e.url)) urls.set(e.url, e);
      const byId = e.movie ? movie : live;
      if (!byId.has(e.id)) byId.set(e.id, e);
      if (e.shared && !byId.has(e.shared)) byId.set(e.shared, e);
    }
    return { urls, live, movie };
  }

  /** The entries by their address and, apart, channels and movies by their id. */
  private places: { urls: Map<string, M3uEntry>; live: Map<string, M3uEntry>; movie: Map<string, M3uEntry> } | null = null;

  episodeUrl(_e: Episode): string {
    throw new Error('M3U playlists have no series');
  }

  async liveChannels(categoryId?: string): Promise<LiveChannel[]> {
    const l = this.shownLists;
    return (categoryId === undefined ? l.channels : l.channelsIn[categoryId] || []).slice();
  }

  /**
   * Its guides as one, each in turn (together they would not fit); where two describe a channel, the
   * first one's. Each read for its channels, and moved by their tvg-shift and its guideShift.
   */
  async guide(stop?: AbortSignal, early?: (kept: EpgGuide) => void): Promise<EpgGuide> {
    if (!this.guideUrls.length) return EpgGuide.empty;
    const guides: EpgGuide[] = [];
    const channels = this.guideChannels();
    // A copy kept shows early only where the list has one guide: of several, each would replace the
    // last. Read for its channels, as the one downloaded is
    const one =
      this.guideUrls.length === 1 && early
        ? (kept: EpgGuide) => void kept.matched(channels, this.guideShift).then(early, () => undefined)
        : undefined;
    for (const url of this.guideUrls) {
      if (stop && stop.aborted) return EpgGuide.empty;
      if (!/^https?:\/\//i.test(url)) continue;
      const guide = await loadXmltv(url, `epg-${stableHash(url)}`, this.refetchGuide ? 0 : undefined, stop, one);
      guides.push(await guide.matched(channels, this.guideShift));
    }
    return guides.length ? EpgGuide.merge(guides) : EpgGuide.empty;
  }

  /**
   * What its guides are read for: its channels, all of them (also those a profile hides: the guide
   * is the playlist's), by the guide id, the names and the tvg-shift of each.
   */
  private guideChannels(): GuideChannel[] {
    const out: GuideChannel[] = [];
    for (const e of this.entries) {
      if (e.movie) continue;
      const names = [e.name];
      const tvgName = e.attrs['tvg-name'];
      if (tvgName && tvgName !== e.name) names.push(tvgName);
      out.push({ id: e.guideId, names, shift: parseTvgShift(e.attrs['tvg-shift']) });
    }
    return out;
  }

  catchupUrl(): string | null {
    return null;
  }

  async shortEpg(): Promise<EpgEntry[]> {
    return [];
  }

  liveUrl(c: LiveChannel): string {
    return this.current('live', c.id, c.url);
  }

  /** The #EXTVLCOPT:http-user-agent the entry at [url] declares. */
  userAgentFor(url: string): string | undefined {
    if (!this.userAgents) {
      const map: Record<string, string> = {};
      for (const e of this.entries) if (e.userAgent) map[e.url] = e.userAgent;
      this.userAgents = map;
    }
    return this.userAgents[url];
  }
}
