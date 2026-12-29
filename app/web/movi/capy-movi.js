// How the app plays a file in a browser: a <movi-player> inside a container the app shows, with
// the two things the panel's films were measured to need (2026-11-11):
//
//  - HevcFixSource: the newest MKVs are 10-bit HEVC labelled "Main". Every hardware decoder sets
//    itself up from that label and refuses the stream; relabelled "Main 10" as the bytes arrive,
//    they play. Software decoders ignore the label.
//  - the decode guard: a tablet's decoder may take the stream and still give no picture (an error,
//    no frames at all, or black ones). movi only falls back to software by itself when the
//    hardware refuses the codec up front, so the guard watches, and plays the film again in
//    software from the same point, in the same language.
//
// One host per app player (see lib/player/movi_player_web.dart). The container stays the same for
// the whole session: Flutter shows it once, and the <movi-player> inside comes and goes. That
// matters because the element builds its player when it enters the document and destroys it when
// it leaves.
//
// Everything the app needs to know is sent as one `capy` event on the container, whose detail is a
// snapshot of the player (time, length, size, state...) plus what happened (`type`).
import { HttpSource } from './element.js';

// ---------------------------------------------------------------------------------------------
// The HEVC label fix
//
// Same length in, same length out: only two bytes of each SPS (and of the hvcC header) change, so
// every offset the demuxer asks for stays where it was.
//
// Where the profile lives:
//  - hvcC (MKV CodecPrivate / MP4 hvcC box): byte 1 = profile_space(2) tier(1) profile_idc(5),
//    bytes 2..5 the compatibility flags, flag[j] being bit 31-j of them
//  - every SPS NAL (type 33): byte 3 = the same profile byte, byte 4 the first flag byte. An encoder
//    repeats the SPS before every keyframe, and the decoder believes the latest one, so all of them
//    have to change, not only the header's.

const MAIN = 1;
const MAIN10 = 2;
/** Bytes read on each side of what was asked, so an SPS cut by the edge of a read is still seen. */
const MARGIN = 16;
const SPS_PREFIX = 12;

const indexOf = (hay, needle, from) => {
  const first = needle[0];
  outer: for (let i = from; i <= hay.length - needle.length; i++) {
    if (hay[i] !== first) continue;
    for (let k = 1; k < needle.length; k++) if (hay[i + k] !== needle[k]) continue outer;
    return i;
  }
  return -1;
};

/** The hvcC of a 10-bit stream labelled Main, and the SPS it carries; null when not this case. */
const findHvcc = (b) => {
  for (let i = 0; i + 23 < b.length; i++) {
    // version 1, profile idc Main, 4:2:0, luma and chroma 10-bit
    if (b[i] !== 0x01 || (b[i + 1] & 0x1f) !== MAIN || b[i + 16] !== 0xfd || b[i + 17] !== 0xfa || b[i + 18] !== 0xfa) continue;
    let p = i + 23;
    const arrays = b[i + 22];
    for (let a = 0; a < arrays && p + 3 <= b.length; a++) {
      const type = b[p] & 0x3f;
      const count = (b[p + 1] << 8) | b[p + 2];
      p += 3;
      for (let n = 0; n < count && p + 2 <= b.length; n++) {
        const len = (b[p] << 8) | b[p + 1];
        p += 2;
        if (type === 33 && len >= SPS_PREFIX && p + SPS_PREFIX <= b.length) {
          return { at: i, sps: b.slice(p, p + SPS_PREFIX) };
        }
        p += len;
      }
    }
  }
  return null;
};

const relabel = (b, at) => {
  b[at] = (b[at] & 0xe0) | MAIN10;
  // Main 10 compatible on, Main off: a 10-bit stream cannot be decoded as Main
  b[at + 1] = (b[at + 1] | 0x20) & ~0x40;
};

// ---------------------------------------------------------------------------------------------
// The shape of an MPEG-2 picture
//
// A TV channel captured off the air sends 16:9 (or 4:3) as 720×480 or 720×576: its pixels are not
// square, and every sequence header says what shape the picture is. movi draws the pixels square,
// so a 16:9 channel showed squeezed to 3:2. The header is read here, as the bytes go by, and the app
// gives the picture its shape (see lib/player/movi_player_web.dart, MoviPicture).

/** What aspect_ratio_information says of the picture's shape: 1 is square pixels, nothing to do. */
const SHAPES = { 2: 4 / 3, 3: 16 / 9, 4: 2.21 };

/** The last MPEG-1/2 video sequence header in [b]: its size and shape; null when there is none. */
const findSequence = (b) => {
  let found = null;
  for (let i = b.indexOf(0xb3, 3); i >= 0 && i + 4 < b.length; i = b.indexOf(0xb3, i + 1)) {
    if (b[i - 1] !== 1 || b[i - 2] !== 0 || b[i - 3] !== 0) continue;
    const w = (b[i + 1] << 4) | (b[i + 2] >> 4);
    const h = ((b[i + 2] & 0x0f) << 8) | b[i + 3];
    const aspect = b[i + 4] >> 4;
    if (w > 0 && h > 0 && aspect >= 1 && aspect <= 4) found = { w, h, aspect };
  }
  return found;
};

export class HevcFixSource extends HttpSource {
  /** The first bytes of the stream's SPS as the encoder wrote it; null until the header is read. */
  sps = null;
  checkedHeader = false;
  fixed = 0;
  /** The MPEG-2 picture's size and shape, as its latest sequence header says; null for others. */
  sequence = null;

  /** Notes the shape of an MPEG-2 picture in [bytes], which a channel may change (4:3 ↔ 16:9). */
  sniff(bytes) {
    const found = findSequence(bytes);
    if (found) this.sequence = found;
    return bytes;
  }

  fix(bytes) {
    this.sniff(bytes);
    if (!this.checkedHeader) {
      const found = findHvcc(bytes);
      if (found) this.sps = found.sps;
      // The header is in the first read; a stream without the hvcC there is not one of these
      this.checkedHeader = true;
    }
    if (!this.sps) return bytes;
    const header = findHvcc(bytes);
    if (header) relabel(bytes, header.at + 1);
    for (let i = indexOf(bytes, this.sps, 0); i >= 0; i = indexOf(bytes, this.sps, i + 1)) {
      relabel(bytes, i + 3);
      this.fixed++;
    }
    return bytes;
  }

  async read(offset, length) {
    // A live channel (one .ts that never ends) answers with what has arrived, perhaps only the
    // margin before offset: cut down to what was asked, that would read as its end. Its codecs
    // are a TV channel's, never the mislabelled HEVC of a file
    if (this.isEndless && this.isEndless()) return this.sniff(new Uint8Array(await super.read(offset, length))).buffer;
    const size = this.getKnownSize ? this.getKnownSize() : 0;
    const from = Math.max(0, offset - MARGIN);
    const to = size > 0 ? Math.min(size, offset + length + MARGIN) : offset + length + MARGIN;
    const wide = new Uint8Array(await super.read(from, to - from));
    this.fix(wide);
    const start = offset - from;
    return wide.slice(start, start + Math.min(length, wide.length - start)).buffer;
  }

  // The player also peeks at bytes it already has, without a read: those must be fixed too
  peekHead(offset, length) { return this.peekFixed('peekHead', offset, length); }
  peekMetadata(offset, length) { return this.peekFixed('peekMetadata', offset, length); }
  peekRange(offset, length) { return this.peekFixed('peekRange', offset, length); }

  peekFixed(name, offset, length) {
    const from = Math.max(0, offset - MARGIN);
    const wide = super[name](from, length + (offset - from) + MARGIN);
    if (wide && wide.length >= length + (offset - from)) {
      return this.fix(new Uint8Array(wide)).subarray(offset - from, offset - from + length);
    }
    // The margin is not there yet: fix what was asked for, as it is
    const exact = super[name](offset, length);
    return exact ? this.fix(new Uint8Array(exact)) : null;
  }

  // A shared buffer would hand the demuxer the bytes as they came; with none it reads through us
  getSharedBuffer() { return null; }
}

// ---------------------------------------------------------------------------------------------
// The decode guard's limits

const TICK_MS = 500;
/** Seconds of film played with no new frame before the picture counts as stuck. */
const STUCK_LIMIT = 3;
/** Seconds of film played on black frames alone before the decoder counts as blind. */
const BLACK_LIMIT = 10;
/** Waiting this long with no new frame, while SOUND_READY seconds of sound are decoded, blames the decoder. */
const WAIT_LIMIT_MS = 4000;
const SOUND_READY = 5;
/** Back on screen after a while hidden, the picture catches up with the sound this long before it is judged. */
const SHOWN_AGAIN_MS = 3000;
/** A frame whose brightest sampled pixel is darker than this is black. */
const BLACK_LUMA = 20;
const DECODE_ERROR = /decod|encodingerror|operationerror|codec/i;

/** The element's events the app hears of, as a `capy` event with a fresh snapshot. */
const FORWARDED = [
  'play', 'pause', 'playing', 'waiting', 'ended', 'timeupdate', 'durationchange', 'resize',
  'volumechange', 'ratechange', 'seeking', 'seeked', 'statechange', 'loadedmetadata', 'canplay',
  'progress', 'trackschange', 'audiotrackchange', 'subtitletrackchange',
];
/** Events after which the track lists are sent along. */
const TRACK_EVENTS = new Set(['trackschange', 'audiotrackchange', 'subtitletrackchange', 'loadedmetadata', 'canplay', 'playing']);
/** The time is sent this often at most while playing: more is redrawing the screen for nothing. */
const TIME_EVERY_MS = 250;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

class CapyMoviHost {
  constructor(container) {
    this.container = container;
    this.el = null;
    this.mode = 'hardware';
    this.session = 0;
    this.volume = 1;
    this.muted = false;
    this.rate = 1;
    this.fit = 'contain';
    this.switched = null; // why it went to software, once it has
    this.timer = 0;
    this.wantPlay = false;
    this.target = null; // where it was told to go, until it gets there (see time)
    this.sampler = 0;
    this.sampleVideo = null;
    this.luma = null;
    this.lastTimeSent = 0;
    this.tracksSent = '';
  }

  /**
   * Plays [url]. opts: start (s), hardware (false starts in software), fix (false skips the HEVC
   * fix), headers, paused (opens without playing).
   */
  async open(url, opts = {}) {
    this.close();
    const session = ++this.session;
    this.url = url;
    this.opts = opts;
    this.switched = null;
    this.wantPlay = !opts.paused;
    this.target = opts.start > 0 ? opts.start : null;
    // Tracks to put on once the element has read the file: the file's own defaults for now
    this.wantAudio = null;
    this.wantSub = undefined;
    // The element only builds its player inside the document: Flutter may not have put the
    // container there yet on the first open
    for (let i = 0; i < 200 && !this.container.isConnected; i++) {
      await sleep(50);
      if (session !== this.session) return;
    }
    if (session !== this.session) return;
    this.mount(opts.hardware === false ? 'software' : 'hardware', opts.start || 0, null, undefined, !opts.paused);
  }

  /** Lets go of the film; the container stays, empty. */
  close() {
    this.session++;
    this.unmount();
    this.source = null;
    this.target = null;
  }

  mount(mode, at, audio, sub, play) {
    this.unmount();
    this.mode = mode;
    const el = document.createElement('movi-player');
    if (play) el.setAttribute('autoplay', '');
    // Its own remembered volume, speed and languages would fight the app's
    el.setAttribute('persist', 'none');
    el.setAttribute('nohotkeys', '');
    el.setAttribute('doubletap', 'false');
    el.setAttribute('playsinline', '');
    el.setAttribute('tabindex', '-1');
    el.setAttribute('objectfit', this.fit);
    el.setAttribute('volume', String(this.volume));
    if (this.muted) el.setAttribute('muted', '');
    if (this.rate !== 1) el.setAttribute('playbackrate', String(this.rate));
    if (mode === 'software') el.setAttribute('sw', '');
    if (at > 0) el.setAttribute('startat', String(at));
    // The app's own widgets take every touch, click and key: the picture is only a picture
    el.style.cssText = 'display:block;width:100%;height:100%;pointer-events:none;outline:none';

    this.errors = [];
    this.waits = 0;
    for (const name of FORWARDED) {
      el.addEventListener(name, (e) => {
        if (el !== this.el) return; // one that was let go
        if (name === 'statechange' && e.detail === 'buffering') this.waits++;
        // Muted from its small window's own button or M key (see pip): the app's button follows
        if (name === 'volumechange') this.muted = !!el.muted;
        if (name === 'timeupdate') {
          const now = performance.now();
          if (now - this.lastTimeSent < TIME_EVERY_MS) return;
          this.lastTimeSent = now;
        }
        if (name === 'seeked') this.target = null;
        this.emit(name);
      });
    }
    el.addEventListener('error', (e) => {
      if (el !== this.el) return;
      const message = String((e.detail && (e.detail.message || e.detail)) || 'error');
      this.errors.push(message);
      // On hardware a decoder's error is the guard's to mend, not the app's to show
      if (this.mode === 'hardware' && DECODE_ERROR.test(message)) return this.check();
      this.emit('error', { message });
    });
    // The screen movi paints when it gives up, with no error event: a codec the hardware will not
    // take up front (an Xvid AVI) offers its "Try software decoding" button, which is the guard's
    // to press; anything else is the app's to say, now rather than when its wait runs out
    el.addEventListener('errordisplay', (e) => {
      if (el !== this.el) return;
      // A live channel whose connection dropped: the error before this screen said so, and the
      // app opens the channel again. Not the decoder's doing, whatever the screen offers
      if (CapyMoviHost.dropped(this.source)) return;
      const d = e.detail || {};
      if (this.mode === 'hardware' && d.canTrySoftware) return this.toSoftware(`hardware refused: ${d.title || 'format'}`);
      const message = [d.title, d.message].filter(Boolean).join(': ') || 'error';
      this.errors.push(message);
      this.emit('error', { message });
    });
    // Its small window opened or closed by its own buttons there (see pip)
    el.addEventListener('pipchange', () => {
      if (el === this.el) this.emit('pip');
    });

    // What the last element already read of the file: its head, so the new one starts from there
    // instead of fetching it again (seconds, through a proxy). Not a live channel's: a new
    // connection starts it wherever the channel is by then
    const before = this.source;
    if (before && !CapyMoviHost.endless(before) && before.url === this.url && before.headBuffer && before.headFilled > 0) {
      try {
        HttpSource.offerWarmHead(this.url, before.headBuffer.slice(0, before.headFilled));
      } catch (e) {
        // Read again, then
      }
    }
    this.source = null;

    this.container.replaceChildren(el);
    this.el = el;
    // After it is in the document: a source set before would wait for nothing
    if (this.opts.fix === false) {
      el.src = this.url;
    } else {
      this.source = new HevcFixSource(this.url, this.opts.headers || {});
      el.sourceAdapter = this.source;
    }
    if (audio != null) this.wantAudio = audio;
    if (sub !== undefined) this.wantSub = sub;
    if (this.wantAudio != null || this.wantSub !== undefined) this.applyWanted(el);
    this.watch = { lastFrames: -1, frameAt: null, black: 0, sawPicture: false, lastT: null, waitFrames: null, waitSince: null, hidden: false, shownAt: null };
    this.landed = false;
    if (mode === 'hardware') {
      this.sample();
      this.timer = setInterval(() => this.check(), TICK_MS);
    }
    this.watchSubtitles(el);
    this.emit('decoder', { why: this.switched || '' });
  }

  unmount() {
    clearInterval(this.timer);
    this.timer = 0;
    this.unsample();
    if (this.subtitleObserver) this.subtitleObserver.disconnect();
    this.subtitleObserver = null;
    clearTimeout(this.subtitleWait);
    this.subtitleSent = '';
    const el = this.el;
    this.el = null;
    this.tracksSent = '';
    // Its small window goes with it: the picture there is this element's canvas. The browser
    // only opens one from a tap or a key, so the next element does not get it back by itself
    const pip = el && el._pipWindow;
    if (pip) {
      try {
        pip.close();
      } catch (e) {
        // Gone already
      }
    }
    if (el) el.remove();
    if (pip) this.emit('pip');
  }

  /**
   * Text subtitles, for the app to draw in its own style. movi writes the current cue into an
   * overlay of its own, under the app's controls and in a grey of its choosing; that overlay is
   * made invisible and its text sent on as a `subtitle` event. A picture subtitle (a Blu-ray's)
   * is an image there, and stays movi's to show.
   */
  watchSubtitles(el) {
    let tries = 0;
    const attach = () => {
      if (el !== this.el) return;
      const overlay = el.subtitleOverlay;
      if (!overlay) {
        if (tries++ < 200) this.subtitleWait = setTimeout(attach, 300);
        return;
      }
      const send = () => {
        if (el !== this.el) return;
        const picture = !!overlay.querySelector('img, canvas');
        const opacity = picture ? '' : '0';
        if (overlay.style.opacity !== opacity) overlay.style.opacity = opacity;
        // opacity keeps the text laid out, so its lines still read as lines
        const text = picture ? '' : (overlay.innerText || '').split('\n').map((l) => l.trim()).filter(Boolean).join('\n');
        if (text === this.subtitleSent) return;
        this.subtitleSent = text;
        this.container.dispatchEvent(new CustomEvent('capy', { detail: { type: 'subtitle', subtitle: text } }));
      };
      this.subtitleObserver = new MutationObserver(send);
      this.subtitleObserver.observe(overlay, { childList: true, subtree: true, characterData: true });
      send();
    };
    attach();
  }

  // -------------------------------------------------------------------------------------------
  // What the app tells it

  // While it still reads the file the element goes by its autoplay once it is ready, whatever was
  // said meanwhile: the attribute follows the viewer too

  play() {
    this.wantPlay = true;
    const el = this.el;
    if (!el) return;
    el.setAttribute('autoplay', '');
    el.play().catch(() => {});
  }

  pause() {
    this.wantPlay = false;
    const el = this.el;
    if (!el) return;
    el.removeAttribute('autoplay');
    el.pause();
  }

  /**
   * Opens movi's own small window over the other windows, or closes it ([on] false): Document
   * Picture-in-Picture, in Chrome and Edge on a computer. The picture goes there with movi's own
   * controls, and the element shows that it is away. The browser opens it only from a tap or a
   * key. Whether the window is as asked after.
   */
  async pip(on) {
    const el = this.el;
    const dpip = window.documentPictureInPicture;
    if (!el || !dpip || typeof el.togglePiP !== 'function') return false;
    if (!!el._pipWindow !== on) {
      // movi asks for a window of the pixels' shape: the shape the picture has on the page is
      // asked for instead. The page cannot change it once open: the tap that opened it is spent
      const shape = on ? this.pipShape(el) : 0;
      const request = dpip.requestWindow;
      if (shape > 0) {
        dpip.requestWindow = (o) =>
          request.call(dpip, o && o.width > 0 && o.height > 0 ? CapyMoviHost.shaped(o, shape) : o);
      }
      try {
        await el.togglePiP();
      } finally {
        if (shape > 0) delete dpip.requestWindow;
      }
    }
    const win = el._pipWindow;
    if (win && !win.capyWatched) {
      win.capyWatched = true;
      this.fitPip(el, win);
      // Closed with its own ✕ or the browser's "back to tab": movi takes its picture back but says
      // nothing, so it is said here, once movi has done so. Closed by pip(false), or by movi's own
      // button there, it was said already
      win.addEventListener('pagehide', () =>
        setTimeout(() => {
          if (el === this.el) this.emit('pip', { closed: true });
        }, 0),
      );
    }
    if (el === this.el) this.emit('pip');
    return !!el._pipWindow === on;
  }

  /**
   * The shape the picture has on the page where movi only fills its box (setFit 'fill'): the
   * box's, which the app shaped (a TV channel's 16:9 sent as 720×480, the app's own shape). 0
   * where movi keeps the picture's shape itself.
   */
  pipShape(el) {
    if (this.fit !== 'fill') return 0;
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0 ? r.width / r.height : 0;
  }

  /** The size [o] that movi asks its small window for, made of [shape]. */
  static shaped(o, shape) {
    return shape >= 1 ? { ...o, height: Math.round(o.width / shape) } : { ...o, width: Math.round(o.height * shape) };
  }

  /**
   * movi's small window made right for what plays. A live channel has nothing behind or ahead to
   * go to: its bar, times and ±10 s go, and its arrow keys, which would move the element itself.
   * A picture movi only fills its box with keeps the shape it has on the page, whatever the
   * window's (the browser opens it as big as the last one). And the element's "bring back" under
   * the app's controls goes, as nothing reaches it there: the app's own button does that.
   */
  fitPip(el, win) {
    const doc = win.document;
    if (CapyMoviHost.endless(this.source)) {
      const style = doc.createElement('style');
      style.textContent = '.pip-progress-row, .seek-back, .seek-fwd { display: none !important; }';
      (doc.head || doc.body).appendChild(style);
      // Before movi's own, on the document
      win.addEventListener(
        'keydown',
        (e) => {
          if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') e.stopImmediatePropagation();
        },
        true,
      );
    }
    // Drawn to fill a box of that shape, which the window's style fits in it (object-fit
    // contain), in the middle, the subtitles with it. After movi's own, on each change of size,
    // which would fill the window
    const shape = this.pipShape(el);
    if (shape > 0) {
      const style = doc.createElement('style');
      style.textContent =
        'html, body { height: 100% !important; }' +
        '.movi-subtitle-overlay { top: 50% !important; left: 50% !important; transform: translate(-50%, -50%) !important; }';
      (doc.head || doc.body).appendChild(style);
      const keep = () => {
        let w = win.innerWidth, h = win.innerHeight;
        if (el._pipWindow !== win || !el.player || !(w > 0 && h > 0)) return;
        if (w / h > shape) w = Math.round(h * shape);
        else h = Math.round(w / shape);
        el.player.resizeCanvas(w, h);
      };
      win.addEventListener('resize', keep);
      keep();
    }
    const back = el.pipPlaceholder && el.pipPlaceholder.querySelector('button');
    if (back) back.style.display = 'none';
  }

  /** Whether [source] reads a live channel: one .ts that never ends, read as it comes. */
  static endless(source) {
    try {
      return !!(source && source.isEndless && source.isEndless());
    } catch (e) {
      return false;
    }
  }

  /** Whether [source] read a live channel whose connection dropped (or went quiet). */
  static dropped(source) {
    try {
      return CapyMoviHost.endless(source) && !!(source.getFatalError && source.getFatalError());
    } catch (e) {
      return false;
    }
  }

  seek(t) {
    const el = this.el;
    if (!el) return;
    // A live channel is read as it comes: there is nothing behind or ahead to go to
    if (CapyMoviHost.endless(this.source)) return;
    t = Math.max(0, t);
    // Kept until it gets there: software taking over on the way goes there too, not to where the
    // clock still is, the film's start when it resumes
    this.target = t;
    let state = 'idle';
    try {
      state = (el.player && el.player.getState && el.player.getState()) || 'idle';
    } catch (e) {
      state = 'idle';
    }
    // Still reading the file: once read it goes to its startat, which would undo this seek. It
    // starts here instead
    if (!el.player || state === 'idle' || state === 'loading') {
      el.setAttribute('startat', String(t));
      this.landed = false;
      return;
    }
    el.currentTime = t;
  }

  setVolume(v) {
    this.volume = Math.max(0, Math.min(1, v));
    if (this.el) this.el.volume = this.volume;
    this.emit('volumechange');
  }

  setMuted(m) {
    this.muted = !!m;
    if (this.el) this.el.muted = this.muted;
    this.emit('volumechange');
  }

  setRate(r) {
    this.rate = r > 0 ? r : 1;
    if (this.el) this.el.playbackRate = this.rate;
    this.emit('ratechange');
  }

  /** contain, cover, fill or zoom, as movi's objectfit. */
  setFit(fit) {
    this.fit = fit;
    if (this.el) this.el.setAttribute('objectfit', fit);
  }

  /** Whether [el] has read the file's tracks, so one can be picked. */
  static knowsTracks(el) {
    try {
      return !!(el && el.player && el.player.getAudioTracks && el.player.getAudioTracks().length > 0);
    } catch (e) {
      return false;
    }
  }

  selectAudio(id) {
    const el = this.el;
    if (!el) return false;
    // Not read yet (a software player taking over): it gets this one once it has
    if (!CapyMoviHost.knowsTracks(el)) {
      this.wantAudio = id;
      this.applyWanted(el);
      return true;
    }
    try {
      const ok = el.pickAudioTrack ? el.pickAudioTrack(id) : el.player.selectAudioTrack(id);
      this.emit('audiotrackchange');
      return ok !== false;
    } catch (e) {
      return false;
    }
  }

  /** [id] null for none. */
  async selectSubtitle(id) {
    if (id === undefined) id = null;
    const el = this.el;
    if (!el) return false;
    if (!CapyMoviHost.knowsTracks(el)) {
      this.wantSub = id;
      this.applyWanted(el);
      return true;
    }
    try {
      const ok = await (el.pickSubtitleTrack ? el.pickSubtitleTrack(id) : el.player.selectSubtitleTrack(id));
      this.emit('subtitletrackchange');
      return ok !== false;
    } catch (e) {
      return false;
    }
  }

  // -------------------------------------------------------------------------------------------
  // What it tells the app

  /**
   * Seconds of the film ready ahead of the play head. Not the element's `buffered`: movi works
   * that out from the bytes read, and once it has read the end of the file (where an MKV keeps
   * its index) it says the whole film is there. The sound it has decoded ahead is what is
   * really in hand.
   */
  ahead() {
    const p = this.el && this.el.player;
    return p ? this.soundReady(p) : 0;
  }

  snapshot(type) {
    const el = this.el, p = el && el.player;
    let state = 'idle';
    try {
      state = (p && p.getState && p.getState()) || 'idle';
    } catch (e) {
      state = 'idle';
    }
    const duration = el ? el.duration : 0;
    const t = el ? this.time(el, state) : 0;
    let frames = 0;
    try {
      const health = p && p.getRenderHealth && p.getRenderHealth();
      frames = (health && health.framesPresented) || 0;
    } catch (e) {
      frames = 0;
    }
    const buffered = Number.isFinite(duration) && duration > 0 ? Math.min(duration, t + this.ahead()) : t + this.ahead();
    return {
      type,
      t,
      duration: Number.isFinite(duration) ? duration : 0,
      buffered,
      paused: el ? el.paused : true,
      ended: el ? !!el.ended : false,
      state,
      w: el ? el.videoWidth || 0 : 0,
      h: el ? el.videoHeight || 0 : 0,
      // Pictures shown, and whether t is where it is or where it is going: w and h come from the
      // file's header, before anything plays
      frames,
      landed: this.landed && this.target == null,
      dar: this.shape(el),
      pip: !!(el && el._pipWindow),
      volume: this.volume,
      muted: this.muted,
      rate: el ? el.playbackRate || this.rate : this.rate,
      mode: this.mode,
    };
  }

  /**
   * The picture's shape (width over height) where its pixels are not square, as an MPEG-2
   * sequence header says; 0 otherwise. Only a header of the picture's own size counts: four
   * bytes of something else may look like one.
   */
  shape(el) {
    const seq = this.source && this.source.sequence;
    if (!seq || !el || seq.w !== el.videoWidth || seq.h !== el.videoHeight) return 0;
    // MPEG-1 writes the pixels' shape in the same place, with other meanings
    try {
      const tm = el.player && el.player.trackManager;
      const v = tm && tm.getActiveVideoTrack ? tm.getActiveVideoTrack() : null;
      if (!v || v.codec !== 'mpeg2video') return 0;
    } catch (e) {
      return 0;
    }
    return SHAPES[seq.aspect] || 0;
  }

  /**
   * Where the film is. An element told to start further on (startat: a software player taking
   * over, a seek while it read the file) says 0, "seeking", for seconds before it gets there:
   * until then, where it is going is the answer.
   */
  time(el, state) {
    const t = el.currentTime || 0;
    if (this.target != null && (state === 'playing' || state === 'paused') && Math.abs(t - this.target) < 2) this.target = null;
    if (this.landed) return t;
    const at = parseFloat(el.getAttribute('startat') || '0') || 0;
    const there = state === 'playing' || state === 'paused' || state === 'ended' || (state === 'buffering' && t > 0);
    if (at <= 0 || there || Math.abs(t - at) < 2) {
      this.landed = true;
      return t;
    }
    return at;
  }

  emit(type, extra) {
    const detail = { ...this.snapshot(type), ...extra };
    if (TRACK_EVENTS.has(type) || type === 'decoder') {
      const tracks = this.tracks();
      const key = JSON.stringify(tracks);
      if (key !== this.tracksSent) {
        this.tracksSent = key;
        detail.tracks = tracks;
      }
    }
    this.container.dispatchEvent(new CustomEvent('capy', { detail }));
  }

  /**
   * What the app's stream info shows, under mpv's property names: the decoder, the codecs, the
   * frame rate, the seconds read ahead.
   */
  info() {
    const el = this.el, p = el && el.player;
    const out = { 'hwdec-current': this.mode === 'hardware' ? 'webcodecs' : 'no', 'capy-switched': this.switched || '' };
    if (!p) return out;
    try {
      // What decodes the picture, not what was asked for: WebCodecs has no MPEG-2 (a channel
      // captured off the air) nor Xvid, and movi decodes those in software by itself
      const decoder = String((p.getStats && p.getStats())['Video Decoder'] || '');
      if (/^software/i.test(decoder)) out['hwdec-current'] = 'no';
      const tm = p.trackManager;
      const v = tm && tm.getActiveVideoTrack ? tm.getActiveVideoTrack() : null;
      const a = tm && tm.getActiveAudioTrack ? tm.getActiveAudioTrack() : null;
      if (v) {
        out['video-format'] = v.codec || '';
        out['container-fps'] = v.frameRate ? String(v.frameRate) : '';
        out['video-bitrate'] = v.bitRate ? String(v.bitRate) : '';
      }
      if (a) {
        out['audio-codec-name'] = a.codec || '';
        out['audio-params/samplerate'] = a.sampleRate ? String(a.sampleRate) : '';
        out['audio-bitrate'] = a.bitRate ? String(a.bitRate) : '';
      }
      out['demuxer-cache-duration'] = String(this.ahead());
      const health = p.getRenderHealth && p.getRenderHealth();
      if (health && health.framesDropped != null) out['frame-drop-count'] = String(health.framesDropped);
    } catch (e) {
      // A player half let go: what was read so far
    }
    return out;
  }

  /** The file's audio and subtitle tracks, and which ones are on. */
  tracks() {
    const p = this.el && this.el.player;
    const none = { audio: [], subtitles: [], audioOn: null, subtitleOn: null };
    if (!p || !p.getAudioTracks) return none;
    try {
      const tm = p.trackManager;
      const a = tm && tm.getActiveAudioTrack ? tm.getActiveAudioTrack() : null;
      const s = tm && tm.getActiveSubtitleTrack ? tm.getActiveSubtitleTrack() : null;
      const shape = (t) => ({
        id: t.id,
        language: t.language || '',
        title: t.label || '',
        codec: t.codec || '',
        channels: t.channels || 0,
        sampleRate: t.sampleRate || 0,
        image: t.subtitleType === 'image',
      });
      return {
        audio: p.getAudioTracks().map(shape),
        subtitles: (p.getSubtitleTracks ? p.getSubtitleTracks() : []).map(shape),
        audioOn: a ? a.id : null,
        subtitleOn: s ? s.id : null,
      };
    } catch (e) {
      return none;
    }
  }

  /**
   * The tracks wanted on [el] (those that were on before a software player took over, or picked
   * while it read the file), once it has read the file. What is wanted is read when it is put on,
   * so a later pick wins.
   */
  async applyWanted(el) {
    if (this.applyingFor === el) return; // one wait per element
    this.applyingFor = el;
    try {
      for (let i = 0; i < 120; i++) {
        await sleep(250);
        if (el !== this.el) return;
        if (!CapyMoviHost.knowsTracks(el)) continue;
        const p = el.player;
        const audio = this.wantAudio, sub = this.wantSub;
        try {
          const tm = p.trackManager;
          const on = tm && tm.getActiveAudioTrack ? tm.getActiveAudioTrack() : null;
          if (audio != null && (!on || on.id !== audio) && p.getAudioTracks().some((t) => t.id === audio)) {
            el.pickAudioTrack(audio);
          }
          if (sub !== undefined) await el.pickSubtitleTrack(sub);
        } catch (e) {
          // A track the element would not take: it plays its own default
        }
        this.emit('trackschange');
        return;
      }
    } finally {
      if (this.applyingFor === el) this.applyingFor = null;
    }
  }

  // -------------------------------------------------------------------------------------------
  // The decode guard
  //
  // Watched on hardware only:
  //  - an error from the decoder
  //  - the clock moving on while no frame is presented: the sound plays, the picture is stuck
  //  - waiting with the sound already in hand and no frame coming: a decoder that swallows packets
  //    without an error keeps movi "buffering" at 0. A slow network looks alike, but then there is
  //    little sound decoded either; here there is plenty
  //  - only black frames for BLACK_LIMIT seconds of film, before any frame with a picture in it.
  //    Once one real frame has been seen the hardware is proven for this film, and the check
  //    stops: films go black on purpose

  check() {
    const el = this.el, p = el && el.player;
    if (!p || this.mode !== 'hardware') return;
    const err = this.errors.find((e) => DECODE_ERROR.test(e));
    if (err) return this.toSoftware(`decoder error: ${err}`);

    const w = this.watch;
    // On a hidden page (another tab, a window over it) movi plays the sound and draws no picture:
    // no decoder's fault. Its own small window is still seen
    if (document.hidden && !el._pipWindow) {
      w.hidden = true;
    } else if (w.hidden) {
      w.hidden = false;
      w.shownAt = performance.now();
    }
    if (w.hidden || (w.shownAt != null && performance.now() - w.shownAt < SHOWN_AGAIN_MS)) {
      w.lastT = w.frameAt = w.waitSince = null;
      return;
    }

    const state = p.getState && p.getState();
    const health = p.getRenderHealth && p.getRenderHealth();
    const frames = health ? health.framesPresented : null;
    if ((state === 'buffering' || state === 'loading' || state === 'ready') && !el.paused) {
      if (w.waitFrames !== frames || w.waitSince == null) {
        w.waitFrames = frames;
        w.waitSince = performance.now();
      }
      const ready = this.soundReady(p);
      const waited = performance.now() - w.waitSince;
      if (ready >= SOUND_READY && waited >= WAIT_LIMIT_MS) {
        return this.toSoftware(`no frame for ${(waited / 1000).toFixed(1)} s with ${ready.toFixed(0)} s of sound ready`);
      }
    } else {
      w.waitSince = null;
    }
    if (state !== 'playing') {
      // Paused, buffering, seeking: the clock is not the picture's to keep up with, and counting
      // starts again once it plays
      w.lastT = null;
      w.frameAt = null;
      return;
    }
    const t = el.currentTime;
    // The film's time moved by more than playing could move it (a seek between two looks, which
    // the state did not show): not seconds of film without a frame
    const jumped = w.lastT != null && (t < w.lastT || t - w.lastT > 2);
    if (jumped) w.frameAt = null;
    if (frames != null) {
      if (frames !== w.lastFrames) {
        // A seek resets the count to 0: any change is a frame (or a fresh start)
        w.lastFrames = frames;
        w.frameAt = t;
      } else if (w.frameAt == null) {
        w.frameAt = t;
      } else if (t - w.frameAt >= STUCK_LIMIT) {
        return this.toSoftware(`no new frame for ${(t - w.frameAt).toFixed(1)} s of film`);
      }
    }
    if (!w.sawPicture && this.luma != null && w.lastT != null && !jumped) {
      if (this.luma < BLACK_LUMA) w.black += Math.max(0, t - w.lastT);
      else {
        w.sawPicture = true;
        this.unsample();
      }
      if (w.black >= BLACK_LIMIT) return this.toSoftware(`only black frames for ${w.black.toFixed(1)} s of film`);
    }
    w.lastT = t;
  }

  /** Seconds of sound decoded ahead, from movi's stats ("Audio Buffer": "123.15s"); 0 if unknown. */
  soundReady(p) {
    try {
      const v = parseFloat(String((p.getStats && p.getStats())['Audio Buffer']));
      return Number.isFinite(v) ? v : 0;
    } catch (e) {
      return 0;
    }
  }

  toSoftware(why) {
    if (this.mode !== 'hardware' || !this.el) return;
    const el = this.el, p = el.player;
    let state = 'idle';
    try {
      state = (p && p.getState && p.getState()) || 'idle';
    } catch (e) {
      state = 'idle';
    }
    // A live channel opens again where it is now, with no place to go back to. A film, where it is
    // or where it was going (a resume, a seek)
    const now = this.time(el, state);
    const at = CapyMoviHost.endless(this.source) ? 0 : Math.max(0, (this.target ?? now) - 1);
    let audio = null, sub = undefined;
    try {
      const tm = p && p.trackManager;
      const a = tm && tm.getActiveAudioTrack && tm.getActiveAudioTrack();
      const s = tm && tm.getActiveSubtitleTrack && tm.getActiveSubtitleTrack();
      // Before it read the file there is nothing to carry over: what was asked for stays wanted
      if (CapyMoviHost.knowsTracks(el)) {
        audio = a ? a.id : null;
        sub = s ? s.id : null;
      }
    } catch (e) {
      audio = null;
      sub = undefined;
    }
    this.switched = why;
    console.info(`capy-movi: hardware gave no picture (${why}); playing in software`);
    // A decoder's error pauses movi: what counts is whether the viewer had it playing
    this.mount('software', at, audio, sub, this.wantPlay);
  }

  // The picture is drawn on a WebGL canvas, which reads back empty once composited; its captured
  // stream does not. A 32x18 copy is enough to tell black from a picture.
  sample() {
    let stream = null;
    try {
      stream = this.el.captureStream(4);
    } catch (e) {
      stream = null;
    }
    if (!stream) return; // nothing to look at: the frame count alone decides
    const video = document.createElement('video');
    video.muted = true;
    video.playsInline = true;
    video.srcObject = stream;
    video.play().catch(() => {});
    const canvas = document.createElement('canvas');
    canvas.width = 32;
    canvas.height = 18;
    const g = canvas.getContext('2d', { willReadFrequently: true });
    this.luma = null;
    this.sampler = setInterval(() => {
      if (video.readyState < 2) return;
      g.drawImage(video, 0, 0, 32, 18);
      const d = g.getImageData(0, 0, 32, 18).data;
      let max = 0;
      for (let i = 0; i < d.length; i += 4) {
        const y = 0.2126 * d[i] + 0.7152 * d[i + 1] + 0.0722 * d[i + 2];
        if (y > max) max = y;
      }
      this.luma = max;
    }, TICK_MS);
    this.sampleVideo = video;
  }

  unsample() {
    clearInterval(this.sampler);
    this.sampler = 0;
    if (this.sampleVideo) {
      this.sampleVideo.srcObject = null;
      this.sampleVideo = null;
    }
    this.luma = null;
  }
}

window.capyMovi = {
  /** A host for [container], the element the app shows. */
  create: (container) => new CapyMoviHost(container),
  HevcFixSource,
};
