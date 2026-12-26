// WARDEN service worker: installable app shell + read-only offline mode.
//
// - The page itself (index.html) is fetched from the network first so a
//   new upload shows up right away; the last good copy is used offline.
// - Pinned CDN libraries and icons are cache-first (their URLs carry an
//   exact version, so a cached copy never goes stale).
// - Supabase data reads (GET /rest/v1/...) are network-first; the last
//   answer for each query is kept so the app can show it while offline.
//   Writes, sign-in and realtime are never touched.
// - The page asks this worker to forget the saved data on sign-out.

const VERSION = 'warden-sw-v3';
// The live site and the /beta/ copy share one origin, so every cache name
// carries this worker's scope; neither copy can touch the other's caches.
const SCOPE = self.registration.scope;
const SHELL_CACHE = VERSION + '-shell@' + SCOPE;
const DATA_CACHE = 'warden-data@' + SCOPE; // not versioned: survives app updates, cleared on sign-out

const SHELL_FILES = [
  './',
  './index.html',
  './rf-terrain-math.js',
  './manifest.json',
  './icon-192.png',
  './icon-512.png',
  './icon-maskable-512.png',
  './apple-touch-icon.png',
  './favicon-32.png',
  './favicon-16.png',
];

const CDN_HOSTS = ['unpkg.com', 'cdn.jsdelivr.net', 'fonts.googleapis.com', 'fonts.gstatic.com'];

self.addEventListener('install', event => {
  event.waitUntil(
    caches.open(SHELL_CACHE)
      // One missing file must not stop the worker from installing.
      .then(cache => Promise.all(SHELL_FILES.map(f => cache.add(f).catch(() => {}))))
  );
});

self.addEventListener('activate', event => {
  event.waitUntil(
    caches.keys()
      .then(keys => Promise.all(keys
        .filter(k => k.startsWith('warden-sw-') && k.endsWith('@' + SCOPE) && k !== SHELL_CACHE)
        .map(k => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('message', event => {
  const type = event.data && event.data.type;
  if (type === 'SKIP_WAITING') self.skipWaiting();
  // Live and beta share one sign-in, so signing out of either clears both copies' saved data.
  if (type === 'CLEAR_DATA') event.waitUntil(caches.keys().then(keys =>
    Promise.all(keys.filter(k => k.startsWith('warden-data')).map(k => caches.delete(k)))));
});

function isSupabaseRead(url, request) {
  return request.method === 'GET' && /\.supabase\.co$/.test(url.hostname) && url.pathname.startsWith('/rest/v1/');
}

// Network first; on failure fall back to the cache. Successful answers
// refresh the cache. The response that came from the cache is marked so
// the page can tell it is looking at saved data.
async function networkFirst(request, cacheName, cacheKey) {
  const cache = await caches.open(cacheName);
  try {
    const response = await fetch(request);
    if (response.ok) cache.put(cacheKey || request, response.clone()).catch(() => {});
    return response;
  } catch (err) {
    const cached = await cache.match(cacheKey || request);
    if (cached) {
      const headers = new Headers(cached.headers);
      headers.set('X-Warden-Offline', '1');
      return new Response(cached.body, { status: cached.status, statusText: cached.statusText, headers });
    }
    throw err;
  }
}

async function cacheFirst(request) {
  const cache = await caches.open(SHELL_CACHE);
  const cached = await cache.match(request);
  if (cached) return cached;
  const response = await fetch(request);
  // Opaque responses (status 0) are fine to keep for pinned CDN files.
  if (response.ok || response.type === 'opaque') cache.put(request, response.clone()).catch(() => {});
  return response;
}

self.addEventListener('fetch', event => {
  const request = event.request;
  if (request.method !== 'GET') return;
  const url = new URL(request.url);

  if (isSupabaseRead(url, request)) {
    // Keyed by URL only (the auth header is not part of the key); the
    // page clears this cache on sign-out so the next person can't see it.
    event.respondWith(networkFirst(request, DATA_CACHE, url.href));
    return;
  }

  // The live worker's scope also covers /beta/; leave that copy to its own worker.
  if (SCOPE.indexOf('/beta/') === -1 && url.pathname.startsWith(new URL('./beta/', SCOPE).pathname)) return;

  if (url.origin === self.location.origin) {
    if (request.mode === 'navigate' || url.pathname.endsWith('/') || url.pathname.endsWith('.html')) {
      // All navigations share one cached copy of the page, whatever the query string.
      event.respondWith(networkFirst(request, SHELL_CACHE, new URL('./index.html', self.registration.scope).href));
      return;
    }
    if (url.pathname.endsWith('sw.js')) return;
    event.respondWith(networkFirst(request, SHELL_CACHE));
    return;
  }

  if (CDN_HOSTS.includes(url.hostname)) {
    event.respondWith(cacheFirst(request));
  }
});

// ── Phone / desktop alerts (sent by supabase/functions/send-push) ──
self.addEventListener('push', event => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch (e) { data = { body: event.data && event.data.text() }; }
  event.waitUntil(self.registration.showNotification(data.title || 'WARDEN', {
    body: data.body || '',
    tag: data.tag,
    icon: 'icon-192.png',
    badge: 'favicon-32.png',
    data: { url: data.url || self.registration.scope },
  }));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  const url = (event.notification.data && event.notification.data.url) || self.registration.scope;
  event.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(list => {
    const open = list.find(c => c.url.startsWith(self.registration.scope));
    return open ? open.focus() : self.clients.openWindow(url);
  }));
});
