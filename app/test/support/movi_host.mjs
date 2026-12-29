// The browser's movi host (web/movi/capy-movi.js) with a pretend <movi-player>, run by
// movi_host_test.dart: node movi_host.mjs <capy-movi.js> <case>. Prints what it did, as JSON.
import fs from 'node:fs';

const [, , file, which] = process.argv;

// What the pretend element is doing
let state = 'loading', frames = 0, sound = '0s', now = 0, ticks = [];

class El extends EventTarget {
  attributes = {};
  style = {};
  currentTime = 0;
  paused = false;
  duration = 7200;
  videoWidth = 1920;
  videoHeight = 1080;
  isConnected = true;
  player = {
    getState: () => state,
    getRenderHealth: () => ({ framesPresented: frames }),
    getStats: () => ({ 'Audio Buffer': sound }),
    getAudioTracks: () => [],
  };
  setAttribute(k, v) { this.attributes[k] = String(v); }
  getAttribute(k) { return this.attributes[k] ?? null; }
  removeAttribute(k) { delete this.attributes[k]; }
  replaceChildren() {}
  remove() {}
  pause() {}
  async play() {}
}

globalThis.window = globalThis;
globalThis.document = { hidden: false, createElement: () => new El() };
// The guard looks every half a second: here the test moves its clock on
Object.defineProperty(globalThis, 'performance', { value: { now: () => now } });
globalThis.setInterval = (f) => { ticks = [f]; return 1; };
globalThis.clearInterval = () => { ticks = []; };
globalThis.setTimeout = () => 0;
console.info = () => {};

const element = 'data:text/javascript,' + encodeURIComponent(
  'export class HttpSource { constructor(url) { this.url = url; } static offerWarmHead() {} }',
);
const code = fs.readFileSync(file, 'utf8').replace("'./element.js'", JSON.stringify(element));
await import('data:text/javascript;base64,' + Buffer.from(code).toString('base64'));

const container = new El();
let last = null;
container.addEventListener('capy', (e) => { last = e.detail; });
const host = window.capyMovi.create(container);

const say = (type, detail) => host.el.dispatchEvent(new CustomEvent(type, { detail }));
const refused = () => say('errordisplay', { title: 'Format Unsupported', canTrySoftware: true });
const broken = () => say('error', { message: 'Video decoder error: EncodingError' });
/** [seconds] of film, with a picture or only the sound. */
const play = (seconds, { picture = true } = {}) => {
  state = 'playing';
  for (let i = 0; i < seconds * 2; i++) {
    now += 500;
    host.el.currentTime += 0.5;
    if (picture) frames += 12;
    ticks.forEach((f) => f());
  }
};
const done = (extra) => ({ mode: host.mode, startat: host.el.getAttribute('startat'), ...extra });

const cases = {
  // Its length is known and it is told where to resume, then the hardware refuses its codec
  async resumedThenRefused() {
    await host.open('u');
    host.seek(3600);
    const going = host.snapshot('progress');
    refused();
    return done({ goingTo: going.t, landed: going.landed });
  },
  async openedThereThenBroken() {
    await host.open('u', { start: 3600 });
    state = 'seeking';
    broken();
    return done();
  },
  // A jump made while it plays, the clock not there yet
  async jumpedThenBroken() {
    await host.open('u');
    play(5);
    host.el = Object.defineProperty(host.el, 'currentTime', { get: () => 5, set() {} });
    host.seek(1800);
    state = 'seeking';
    broken();
    return done();
  },
  // It got there and played on: from where it is, not from where it was told to go
  async landedThenBroken() {
    await host.open('u', { start: 3600 });
    host.el.currentTime = 3600;
    say('seeked');
    play(60);
    broken();
    return done();
  },
  // Another film does not start where the last was going
  async anotherFilm() {
    await host.open('u');
    host.seek(3600);
    await host.open('v');
    refused();
    return done();
  },
  async hiddenPage() {
    await host.open('u');
    play(5);
    document.hidden = true;
    play(60, { picture: false });
    const hidden = host.mode;
    document.hidden = false;
    play(2, { picture: false }); // movi puts its picture back in step
    const back = host.mode;
    play(5);
    return done({ hidden, back });
  },
  // On screen, or in its own small window over a hidden page, a stuck picture is the decoder's
  async stuckOnScreen() {
    await host.open('u');
    play(5);
    play(5, { picture: false });
    return done();
  },
  async stuckInSmallWindow() {
    await host.open('u');
    play(5);
    document.hidden = true;
    host.el._pipWindow = { close() {} };
    play(5, { picture: false });
    return done();
  },
  async stuckOnceBack() {
    await host.open('u');
    play(5);
    document.hidden = true;
    play(10, { picture: false });
    document.hidden = false;
    play(10, { picture: false });
    return done();
  },
  // The header is read, and nothing has played yet
  async headerRead() {
    await host.open('u');
    say('durationchange');
    const read = { w: last.w, frames: last.frames };
    play(1);
    say('playing');
    return done({ read, playing: { frames: last.frames, landed: last.landed } });
  },
};

console.log(JSON.stringify(await cases[which]()));
process.exit(0);
