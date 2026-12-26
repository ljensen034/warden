# WARDEN

Radio communications operations platform for public safety (LACoFD): channel
and talkgroup status, reservations and scheduling, incidents, comm plan
requests, radio inventory and sign-out, UAS, personnel, and the Big Board.

It is a static, installable web app (PWA) backed by Supabase. There is no
build step in this repo: the files here are served as-is.

## Files

| File | What it is |
| --- | --- |
| `index.html` | The whole app: styles, markup and the main script. |
| `rf-terrain-math.js` | Shared RF/terrain math (distance, Fresnel zone, USGS elevation). Must load before the main script. |
| `manifest.json` | PWA manifest. |

The page also expects these files next to it on the host, which are not in
this repo yet: `sw.js`, `icon-192.png`, `icon-512.png`,
`icon-maskable-512.png`, `apple-touch-icon.png`, `favicon-16.png`,
`favicon-32.png`.

## Running locally

Serve the folder over HTTP (opening the file directly won't run the service
worker):

```sh
python3 -m http.server 8000
# then open http://localhost:8000/
```

It talks to the production Supabase project configured near the top of the
main script (`SUPABASE_URL`, `SUPABASE_ANON`). The anon key is public by
design; access control lives in Supabase row-level security policies.

## URL routes

- `/` — sign-in, then the app
- `?req=true[&agency=<slug>]` — public Comm Plan Request form (no sign-in)
- `?status=true[&agency=<slug>]` — read-only public channel status board

## Deploying

`BUILD_VERSION` near the top of the main script is stamped at deploy time;
open tabs compare it against the live page to offer a refresh when a new
build is out. Third-party libraries are loaded from CDNs pinned to exact
versions with integrity hashes; when upgrading one, update its URL and hash
together.

## Test site and releases

There are two copies of the site, built by `.github/workflows/pages.yml`
(GitHub Pages source must be set to "GitHub Actions"):

| Branch | Site | Who it's for |
| --- | --- | --- |
| `main` | https://ljensen034.github.io/warden/ | Every agency |
| `beta` | https://ljensen034.github.io/warden/beta/ | Trying changes first |

Changes are merged into `beta` first and tried on `/beta/` (it shows an
orange "BETA TEST SITE" tag). When they're good, merge `beta` into `main`.
Anything that lands on `main` directly is copied into `beta` automatically.
Both sites use the same Supabase database and the same sign-in, so database
changes still reach everyone at once.

New features can also be released one agency at a time: wrap them in
`featureEnabled('key')`, list the key in `FEATURE_FLAGS`, and switch them on
per agency in Super Admin → Releases.
