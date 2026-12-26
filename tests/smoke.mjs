// Page-load check run by GitHub on every pull request and every change to main.
// 1. Every inline <script> in index.html must parse.
// 2. The page must open in a real browser without script errors and show
//    the sign-in screen. Requests to the Supabase database are blocked so
//    the check never touches live data.
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { extname, join, normalize } from 'node:path';
import vm from 'node:vm';
import { chromium } from 'playwright';

const root = new URL('..', import.meta.url).pathname;
const html = readFileSync(join(root, 'index.html'), 'utf8');
let failures = 0;
const fail = msg => { failures++; console.error('FAIL: ' + msg); };

// 1. Syntax
const scripts = [...html.matchAll(/<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/g)].map(m => m[1]);
scripts.forEach((code, i) => {
  try { new vm.Script(code, { filename: `index.html inline script #${i + 1}` }); }
  catch (e) { fail(`inline script #${i + 1} does not parse: ${e.message}`); }
});
for (const f of ['rf-terrain-math.js', 'sw.js']) {
  try { new vm.Script(readFileSync(join(root, f), 'utf8'), { filename: f }); }
  catch (e) { fail(`${f} does not parse: ${e.message}`); }
}
try { JSON.parse(readFileSync(join(root, 'manifest.json'), 'utf8')); }
catch (e) { fail(`manifest.json is not valid JSON: ${e.message}`); }
console.log(`Parsed ${scripts.length} inline scripts.`);

// 2. Browser
const types = { '.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json', '.png': 'image/png', '.css': 'text/css' };
const server = createServer((req, res) => {
  const path = normalize(decodeURIComponent(new URL(req.url, 'http://x').pathname)).replace(/^(\.\.[/\\])+/, '');
  const file = join(root, path.endsWith('/') ? path + 'index.html' : path);
  try { res.writeHead(200, { 'Content-Type': types[extname(file)] || 'application/octet-stream' }); res.end(readFileSync(file)); }
  catch { res.writeHead(404); res.end('not found'); }
}).listen(0);
const base = `http://localhost:${server.address().port}/`;

const browser = await chromium.launch();
const checks = [
  { name: 'sign-in page', url: base, expect: '#loginUser' },
  { name: 'public comm plan request form', url: base + '?req=true' },
  { name: 'public status board', url: base + '?status=true' },
];
for (const c of checks) {
  const page = await browser.newPage();
  const errors = [];
  page.on('pageerror', e => errors.push(e.message));
  await page.route(/\.supabase\.co\//, r => r.abort());
  await page.goto(c.url, { waitUntil: 'load' });
  await page.waitForTimeout(2000);
  if (errors.length) fail(`${c.name}: script error(s): ${errors.join(' | ')}`);
  if (c.expect && !(await page.$(c.expect))) fail(`${c.name}: expected element ${c.expect} not found`);
  console.log(`${errors.length ? '✗' : '✓'} ${c.name}`);
  await page.close();
}
await browser.close();
server.close();

if (failures) { console.error(`\n${failures} problem(s) found.`); process.exit(1); }
console.log('\nAll checks passed.');
