#!/usr/bin/env node
// Runs a VANTAGE build locally the way vantage.desiramirez.com serves it: the
// same router function, content security policy and feed relay as infra/vantage.tf.
//   node scripts/serve-vantage.mjs <build folder> [port]
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { readFileSync } from 'node:fs';
import { extname, join, resolve, sep } from 'node:path';

const root = resolve(process.argv[2]), port = Number(process.argv[3] ?? 4330);
const infra = (f) => readFileSync(new URL(`../infra/${f}`, import.meta.url), 'utf8');
const handler = new Function(`${infra('functions/vantage-router.js')}; return handler;`)();
const tf = infra('vantage.tf');
const csp = [...tf.match(/content_security_policy = join\(" ", \[([\s\S]*?)\]\)/)[1].matchAll(/"(.*)"/g)].map((m) => m[1]).join(' ');
const feeds = Object.fromEntries([...tf.matchAll(/(\w+)\s+= \{ host = "([^"]+)", ttl = (\d+)/g)].map((m) => [m[1], { host: m[2], ttl: +m[3] }]));
const types = { html: 'text/html; charset=utf-8', js: 'text/javascript', css: 'text/css', json: 'application/json', svg: 'image/svg+xml', png: 'image/png', jpg: 'image/jpeg', webp: 'image/webp', wasm: 'application/wasm', woff: 'font/woff', woff2: 'font/woff2', glb: 'model/gltf-binary' };
const cache = new Map();

createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x');
  const send = (code, type, body) => { res.writeHead(code, { 'Content-Security-Policy': csp, 'X-Content-Type-Options': 'nosniff', 'Content-Type': type }); res.end(body); };
  const querystring = Object.fromEntries([...url.searchParams].map(([k, v]) => [k, { value: v }]));
  const feed = url.pathname.match(/^\/feed\/(\w+)\//)?.[1];
  const out = handler({ request: { uri: url.pathname, querystring, headers: {} } });
  if (out.statusCode || !['GET', 'HEAD'].includes(req.method)) return send(out.statusCode ?? 403, 'text/plain', '');
  if (feed) {
    const { host, ttl } = feeds[feed];
    const query = Object.entries(out.querystring).map(([k, v]) => `${k}=${v.value}`).join('&');
    const target = `https://${host}${out.uri}${query && `?${query}`}`;
    let hit = cache.get(target);
    if (!hit || Date.now() - hit.at > ttl * 1000) {
      try {
        const r = await fetch(target, { redirect: 'manual', signal: AbortSignal.timeout(30000) });
        hit = { at: Date.now(), code: r.status, type: r.headers.get('content-type') ?? 'text/plain', body: Buffer.from(await r.arrayBuffer()) };
      } catch { hit = { at: Date.now(), code: 502, type: 'text/plain', body: '' }; }
      console.log(hit.code, target);
      cache.set(target, hit);
    }
    return send(hit.code, hit.type, hit.body);
  }
  const file = resolve(join(root, decodeURIComponent(out.uri)));
  try {
    if (!file.startsWith(root + sep)) throw 0;
    send(200, types[extname(file).slice(1)] ?? 'application/octet-stream', await readFile(file));
  } catch { console.log(404, url.pathname); send(404, 'text/plain', ''); }
}).listen(port, '127.0.0.1', () => console.log(`http://localhost:${port}`));
