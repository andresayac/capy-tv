// Reading an M3U playlist (app/lib/data/m3u.dart parseM3u, m3uGuideUrl). Nothing else in here, so
// the parsing worker (src/workers/catalog.ts) can run it on a playlist of tens of MB.
import { parseTvgShift, shiftedEpgId } from './epg_ids';
import { isAdultCategory, isAdultTitle, ungrouped } from './models';
import { stableHash } from './values';

export interface M3uEntry {
  name: string;
  url: string;
  attrs: Record<string, string>; // tvg-id, tvg-name, tvg-logo, group-title, catchup…
  userAgent?: string; // #EXTVLCOPT:http-user-agent=…
  /** What it is, worked out as it is read, off the page's thread when the list is big (see identified). */
  id: string;
  /** The id it would have, where an entry before it took it (see parseM3u): what it was saved by once. */
  shared?: string;
  movie: boolean;
  adult: boolean;
  /** The guide id it goes by (see guideIdOf and ownGuideIds). */
  guideId: string;
}

/** The path of [url], without parsing it whole: lists have tens of thousands of entries. */
function pathOf(url: string): string {
  const scheme = url.indexOf('://');
  const start = scheme < 0 ? 0 : url.indexOf('/', scheme + 3);
  if (start < 0) return '';
  let end = url.length;
  for (const c of ['?', '#', '|']) {
    const i = url.indexOf(c, start);
    if (i >= 0 && i < end) end = i;
  }
  return url.slice(start, end);
}

/**
 * On demand, by its address: panels put the type in the path, and elsewhere a video file is one.
 * A list has no episode lists, so a series' entries go with the movies rather than nowhere.
 */
function isMovie(url: string): boolean {
  const path = pathOf(url).toLowerCase();
  return panelVod.test(path) || /\.(mp4|mkv|avi|mov)$/.test(path);
}

/**
 * A panel's movie or episode: /movie/user/password/id. Not any address with /movie/ in it: a
 * channel's /movie/hbo/index.m3u8 is live.
 */
const panelVod = /\/(movie|series)\/[^/]+\/[^/]+\/\d+(\.\w+)?$/;

/** Xtream panels' stream URLs: /[live|movie|series/]user/password/id[.ext]. */
const xtreamPath = /^\/(?:(?:live|movie|series)\/)?[^/]+\/[^/]+\/(\d+)(?:\.\w+)?$/;

/**
 * An id that stays when the provider reorders the list, the same one the Flutter app gives
 * (app/test/fixtures/m3u_ids.json holds both to it): the panel's stream id, which also stays when
 * the password changes, else the URL hashed without what changes on every download. A list's own
 * ids are parseM3u's, which also tells apart two addresses that would share one.
 */
export function m3uId(url: string): string {
  let path = '';
  try {
    // Read as http whatever it is: Chromium of those years takes no rtmp://host/path apart
    path = new URL(url.replace(hasScheme, 'http:')).pathname;
  } catch {
    // Not a URL: hashed whole
  }
  const m = xtreamPath.exec(path);
  return m ? m[1] : m3uHash(url);
}

/** [url] hashed without the parameters that change on every download. */
export const m3uHash = (url: string) => stableHash(steady(url));

/** What expires or is signed anew each time a list is downloaded: "?token=…&expires=…". */
const volatile = ['token', 'expires', 'expire', 'exp', 'st', 'e', 'sig', 'signature', 'hash', 'md5', 'hdnts'];

function steady(url: string): string {
  const q = url.indexOf('?');
  if (q < 0) return url;
  const hash = url.indexOf('#', q);
  const all = url.slice(q + 1, hash < 0 ? url.length : hash).split('&');
  const kept = all.filter((p) => volatile.indexOf(p.split('=')[0].toLowerCase()) < 0);
  if (kept.length === all.length) return url;
  return url.slice(0, q) + (kept.length ? `?${kept.join('&')}` : '') + (hash < 0 ? '' : url.slice(hash));
}

/** An entry's group: its category's name, and id. */
export const groupOf = (e: { attrs: Record<string, string> }) => (e.attrs['group-title'] || '').trim() || ungrouped;

/** [says] of a group's name, asked once per group: a list has few, each of many entries. */
export function perGroup(says: (group: string) => boolean): (group: string) => boolean {
  const known = new Map<string, boolean>();
  return (g) => {
    let v = known.get(g);
    if (v === undefined) known.set(g, (v = says(g)));
    return v;
  };
}

/** [e] with what it is, by itself: what the rest of its list changes is parseM3u's. */
export function identified(e: Pick<M3uEntry, 'name' | 'url' | 'attrs' | 'userAgent'>, adultGroup = isAdultCategory): M3uEntry {
  return {
    ...e,
    id: m3uId(e.url),
    movie: isMovie(e.url),
    guideId: guideIdOf(e),
    // An M3U says nothing about age: its group, its names and an adult="1" are all there is
    adult: adultGroup(groupOf(e)) || isAdultTitle(e.name) || isAdultTitle(e.attrs['tvg-name'] || '') || e.attrs.adult === '1',
  };
}

/**
 * The guide id [e] goes by: its tvg-id; with none, its name, by which the guide's own names for its
 * channels are matched (see EpgGuide.matched).
 */
const guideIdOf = (e: Pick<M3uEntry, 'name' | 'attrs'>) => e.attrs['tvg-id'] || e.attrs['tvg-name'] || e.name;

/**
 * Where [entries] share a guide id but not their tvg-shift ("ITV1" and "ITV1 +1"), those with one
 * get an id of their own (see shiftedEpgId): the guide is kept by id, and one's times would be the
 * other's too.
 */
function ownGuideIds(entries: M3uEntry[]): void {
  const shifts = entries.map((e) => parseTvgShift(e.attrs['tvg-shift']));
  if (!shifts.some((s) => s !== 0)) return;
  const same = (id: string) => id.trim().toLowerCase(); // as the guide compares them
  const first = new Map<string, number>();
  const differ = new Set<string>();
  entries.forEach((e, i) => {
    const k = same(e.guideId);
    const shift = first.get(k);
    if (shift === undefined) first.set(k, shifts[i]);
    else if (shift !== shifts[i]) differ.add(k);
  });
  entries.forEach((e, i) => {
    if (shifts[i] && differ.has(same(e.guideId))) e.guideId = shiftedEpgId(e.guideId, shifts[i]);
  });
}

/**
 * Parses an extended M3U/M3U8 playlist. Tolerates blank lines, a BOM and \r\n line endings. Read a
 * line at a time, so a big one is not in memory as lines too. [list] is where it came from: an
 * entry's address with no scheme ("live/1.ts") is relative to it. [each] hears how many entries
 * there are, and how far it has read, every so many of them. Of two addresses with the same id (two
 * servers' /hls/news/1), the first keeps it, so what was saved by it stays, and the next go by their
 * address, hashed.
 */
export function parseM3u(text: string, list?: string, each?: (entries: number, share: number) => void): M3uEntry[] {
  const out: M3uEntry[] = [];
  const ids = new Map<string, string>(); // each address's
  const taken = new Set<string>();
  const adultGroup = perGroup(isAdultCategory);
  let name: string | undefined;
  let group: string | undefined; // #EXTGRP, before #EXTINF or after it, kept apart until the address
  let ua: string | undefined;
  let attrs: Record<string, string> = {};
  let described = false; // an #EXTINF came for the next entry
  let header = true; // the first line with something in it is still to come
  let headerShift: string | undefined; // the header's tvg-shift: every channel's that has none of its own
  let told = 0;
  let at = 0;
  while (at < text.length) {
    let end = text.indexOf('\n', at);
    if (end < 0) end = text.length;
    const line = text.slice(at, end).trim(); // the BOM and any \r go here
    at = end + 1;
    if (!line) continue;
    if (header) {
      header = false;
      if (line.slice(0, 7).toUpperCase() === '#EXTM3U') {
        const re = /([\w-]+)\s*=\s*("[^"]*"|'[^']*'|[^\s,"']+)/g;
        let m: RegExpExecArray | null;
        while ((m = re.exec(line))) if (m[1].toLowerCase() === 'tvg-shift') headerShift = unquoted(m[2]);
      }
    }
    const upper = line.slice(0, 12).toUpperCase();
    // An HLS manifest: its lines are its segments or variants, not channels
    if (line.indexOf('#EXT-X-TARGETDURATION') === 0 || line.indexOf('#EXT-X-STREAM-INF') === 0) return [];
    if (upper.indexOf('#EXTINF') === 0) {
      described = true;
      // #EXTINF:-1 tvg-id="x" group-title="y",Channel name, which may contain commas
      const comma = firstCommaOutsideQuotes(line);
      name = comma < 0 ? undefined : line.slice(comma + 1).trim() || undefined;
      const head = comma < 0 ? line : line.slice(0, comma);
      attrs = {};
      // With a quote missing, a value never closed ends where the next name=" starts
      const unclosed = head.split('"').length % 2 === 0;
      const re = unclosed
        ? /([\w-]+)\s*=\s*("(?:(?!\s[\w-]+=")[^"])*"?|'[^']*'|[^\s,"']+)/g
        : /([\w-]+)\s*=\s*("[^"]*"|'[^']*'|[^\s,"']+)/g;
      let m: RegExpExecArray | null;
      // Empty values are none: group-title="" is no group, tvg-logo="" no logo
      while ((m = re.exec(head))) {
        let v = unquoted(m[2]);
        if (unclosed && v[0] === '"') v = v.slice(1).trim();
        if (v) attrs[m[1].toLowerCase()] = v;
      }
      if (attrs['user-agent'] && !ua) ua = attrs['user-agent'];
    } else if (upper.indexOf('#EXTGRP:') === 0) {
      group = line.slice(8).trim() || group;
    } else if (/^#EXTVLCOPT:http-user-agent=/i.test(line)) {
      ua = unquoted(line.slice(27)) || ua;
    } else if (line[0] !== '#' && (described || streamAddress.test(line))) {
      // Only an entry described, or an address: a web page or "Account expired" sent with a 200
      // would otherwise be a list of channels called <html> and the like.
      // "address|User-Agent=x&Referer=y": the address alone; of what goes with it AVPlay takes only
      // the user agent (Referer, Origin and cookies it cannot send)
      let url = line;
      const bar = line.indexOf('|');
      if (bar > 0) {
        url = line.slice(0, bar);
        for (const pair of line.slice(bar + 1).split('&')) {
          const eq = pair.indexOf('=');
          if (eq > 0 && pair.slice(0, eq).trim().toLowerCase() === 'user-agent') ua = unescaped(pair.slice(eq + 1).trim());
        }
      }
      if (group && !attrs['group-title']) attrs['group-title'] = group;
      if (headerShift && !attrs['tvg-shift']) attrs['tvg-shift'] = headerShift;
      const whole = addressOf(url, list);
      if (whole) {
        const e = identified({ name: name || attrs['tvg-name'] || url, url: whole, attrs, userAgent: ua }, adultGroup);
        const alone = e.id;
        e.id = ids.get(whole) || (taken.has(alone) ? m3uHash(whole) : alone);
        if (e.id !== alone) e.shared = alone;
        ids.set(whole, e.id);
        taken.add(e.id);
        out.push(e);
      }
      name = undefined;
      group = undefined;
      ua = undefined;
      attrs = {};
      described = false;
      if (each && out.length >= told + 1024) {
        told = out.length;
        each(told, at / text.length);
      }
    }
  }
  ownGuideIds(out);
  return out;
}

function unquoted(v: string): string {
  v = v.trim();
  return v.length >= 2 && (v[0] === '"' || v[0] === "'") && v[v.length - 1] === v[0] ? v.slice(1, -1) : v;
}

/** [v] without its %-escapes; as it is when they are none ("Player 100%"), rather than losing the whole list. */
function unescaped(v: string): string {
  try {
    return decodeURIComponent(v);
  } catch {
    return v;
  }
}

/** A line that can only be an entry, with no #EXTINF before it: scheme://something. */
const streamAddress = /^[a-z][a-z0-9+.-]*:\/\/\S+$/i;

/**
 * [url] as the player gets it: a stream's address, or one relative to the [list] made whole; null
 * for anything else. A list's line with file:// or the like would have the player open what is on
 * the TV, not a channel.
 */
export function addressOf(url: string, list?: string): string | null {
  if (hasScheme.test(url)) return isStreamAddress(url) ? url : null;
  try {
    const whole = new URL(url, list).href;
    return isStreamAddress(whole) ? asFlutterWrites(whole) : null;
  } catch {
    return null; // the list's own address is not known, or this is none
  }
}

/**
 * An address made whole, with the characters escaped that the Flutter app escapes ("[1080p]", a "%"
 * that is no escape) and no others: the ids of both are hashed from it.
 */
function asFlutterWrites(url: string): string {
  const path = url.indexOf('/', url.indexOf('://') + 3); // past the host, which may be an [IPv6] one
  const escaped = url.slice(path).replace(/[[\]\\^`{}]/g, (c) => encodeURIComponent(c));
  const written = escaped.replace(/%([0-9a-f]{2})?/gi, (m, hex?: string) => {
    if (!hex) return '%25';
    const c = String.fromCharCode(parseInt(hex, 16));
    return /[\w.~-]/.test(c) ? c : m.toUpperCase();
  });
  return url.slice(0, path) + written;
}

const hasScheme = /^[a-zA-Z][a-zA-Z0-9+.-]*:/;

/** Whether [url] is of one of the ways streams come. */
export function isStreamAddress(url: string): boolean {
  const m = /^([a-zA-Z][a-zA-Z0-9+.-]*):/.exec(url);
  return !!m && ['http', 'https', 'rtmp', 'rtmps', 'rtsp', 'udp', 'rtp', 'mms'].indexOf(m[1].toLowerCase()) >= 0;
}

/**
 * Whether [text] holds a playlist, as parseM3u would read it: an entry with its #EXTINF line or a
 * bare stream address, at least. A server's error page or an empty answer is none, and may not take
 * the place of a good copy. Stops at the first entry: a real playlist costs nothing to check.
 */
export function isPlaylist(text: string): boolean {
  let described = false;
  let at = 0;
  while (at < text.length) {
    let end = text.indexOf('\n', at);
    if (end < 0) end = text.length;
    const line = text.slice(at, end).trim();
    at = end + 1;
    if (line.indexOf('#EXTINF') === 0) described = true;
    else if (line && line[0] !== '#' && (described || streamAddress.test(line))) return true;
  }
  return false;
}

/**
 * Counts the entries of a playlist as its bytes go by: lines that are neither blank nor a #
 * comment. To say how many have come while a big one still downloads.
 */
export class M3uEntryCounter {
  count = 0;
  private atStart = true;

  add(piece: Uint8Array): void {
    for (let i = 0; i < piece.length; i++) {
      const b = piece[i];
      if (b === 0x0a || b === 0x0d) {
        this.atStart = true;
      } else if (this.atStart && b !== 0x20 && b !== 0x09 && b !== 0xef && b !== 0xbb && b !== 0xbf) {
        this.atStart = false;
        if (b !== 0x23) this.count++;
      }
    }
  }
}

/**
 * The guides an M3U playlist declares in its header (x-tvg-url, url-tvg or tvg-url), up to three:
 * some list several, by commas or spaces, each with channels the others lack.
 */
export function m3uGuideUrls(text: string): string[] {
  const start = text.slice(0, 64 << 10).replace(/^\uFEFF/, '');
  const header = start.split(/\r?\n/).map((l) => l.trim()).filter(Boolean)[0] || '';
  if (header.toUpperCase().indexOf('#EXTM3U') !== 0) return [];
  // In either quotes or none, as the other attributes; without them it may still have commas, and
  // comes right after the "=": after a space it is the next attribute, this one being empty
  const m = /(?:x-tvg-url|url-tvg|tvg-url)\s*=(?:\s*"([^"]+)"|\s*'([^']+)'|([^\s"']+))/i.exec(header);
  return m ? (m[1] || m[2] || m[3]).split(/[,\s]+/).filter(Boolean).slice(0, 3) : [];
}

/** The first guide an M3U playlist declares, if any. */
export function m3uGuideUrl(text: string): string | undefined {
  return m3uGuideUrls(text)[0];
}

/**
 * The comma before the name, past quoted values: the quote that opened one closes it ("L'Equipe").
 * With none there (a quote missing, or one too many) it is the last one right after a quote, where
 * the values end; or the last of all when a value was left open. -1 when the entry has no name.
 */
function firstCommaOutsideQuotes(s: string): number {
  let quote = '';
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (quote) {
      if (c === quote) quote = '';
    } else if (c === '"' || (c === "'" && s[i - 1] === '=')) {
      quote = c;
    } else if (c === ',') {
      return i;
    }
  }
  const last = s.lastIndexOf(quote === "'" ? "'," : '",');
  if (last >= 0) return last + 1;
  return quote ? s.lastIndexOf(',') : -1;
}
