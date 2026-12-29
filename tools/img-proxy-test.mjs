// The development proxy (img-proxy.mjs) alone, against a local server: its own pages and those of this
// machine read pictures and streams through it; any other page open in the browser, or a site whose
// name points here, does not; and an address it cannot read does not end it.
//
//   node tools/img-proxy-test.mjs        exits 1 when a check fails
import { spawn } from 'node:child_process';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

let failed = 0;
function check(name, got, want) {
  const ok = got === want;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${ok ? '' : ` got ${got}, want ${want}`}`);
  if (!ok) failed++;
}

const listen = (server) => new Promise((r) => server.listen(0, '127.0.0.1', () => r(server.address().port)));

// What the proxy fetches: a picture, a router's page and a stream
const types = { '/a.png': 'image/png', '/admin': 'text/html', '/film.ts': 'video/mp2t' };
const upstream = http.createServer((req, res) => {
  res.writeHead(200, { 'Content-Type': types[req.url] });
  res.end('something');
});
const there = `http://127.0.0.1:${await listen(upstream)}`;

const free = http.createServer();
const port = await listen(free);
await new Promise((r) => free.close(r));
const proxy = spawn(process.execPath, [path.join(path.dirname(fileURLToPath(import.meta.url)), 'img-proxy.mjs')], {
  env: { ...process.env, PORT: String(port), HOST: '127.0.0.1', ALLOW_ORIGIN: 'https://abc.devtunnels.ms/' },
  stdio: ['ignore', 'pipe', 'inherit'],
});
await new Promise((r) => proxy.stdout.once('data', r));
proxy.stdout.resume();

// Not fetch(): it does not let Host or Origin be set
const get = (address, headers = {}, method = 'GET') =>
  new Promise((resolve) => {
    const req = http.request({ host: '127.0.0.1', port, path: address, method, headers }, (res) => {
      res.resume();
      res.on('end', () => resolve({ status: res.statusCode, allowed: res.headers['access-control-allow-origin'], headers: res.headers }));
    });
    req.on('error', () => resolve({ status: 'no answer' }));
    req.end();
  });
const picture = `/i?u=${encodeURIComponent(`${there}/a.png`)}`;
const stream = `/v?u=${encodeURIComponent(`${there}/film.ts`)}`;

try {
  for (const [what, address] of [['picture', picture], ['stream', stream]]) {
    check(`a ${what} for the proxy's own page`, (await get(address)).status, 200);
    for (const origin of ['http://localhost:5000', `http://127.0.0.1:${port}`, 'https://abc.devtunnels.ms']) {
      const answer = await get(address, { Origin: origin });
      check(`a ${what} for ${origin}`, answer.status, 200);
      check('  and it may read it', answer.allowed, origin);
    }
    for (const origin of ['https://evil.example', 'http://localhost.evil.example', 'null']) {
      const answer = await get(address, { Origin: origin });
      check(`a ${what} for ${origin}`, answer.status, 403);
      check('  and it may not read that either', answer.allowed, undefined);
    }
    check(`a ${what} by a name that is not the proxy's`, (await get(address, { Host: `evil.example:${port}` })).status, 403);
    check(`a ${what} by the tunnel's name`, (await get(address, { Host: 'abc.devtunnels.ms' })).status, 200);
    check(`a ${what} opened as a page is not one of the proxy's`, (await get(address)).headers['content-security-policy'], 'sandbox');
  }
  check('asking first, from elsewhere', (await get(picture, { Origin: 'https://evil.example' }, 'OPTIONS')).allowed, undefined);
  check('a page is no picture', (await get(`/i?u=${encodeURIComponent(`${there}/admin`)}`)).status, 502);
  check('an address that is not one', (await get('/%')).status, 400);
  check('nor this', (await get('//')).status, 400);
  check('still there after them', (await get(picture)).status, 200);
} finally {
  proxy.kill();
  upstream.close();
}
process.exit(failed ? 1 : 0);
