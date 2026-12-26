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
| `sw.js` | Service worker: makes the app installable and keeps the last loaded data for offline use. |
| `*.png` | App icons and favicons. |
| `supabase/migrations/` | Database changes to run once in the Supabase SQL Editor, in number order (see `SETUP-STEPS.md`). |
| `supabase/functions/` | Edge Functions: `send-push` (phone alerts) and `calendar` (reservations feed). |
| `tests/smoke.mjs` | Page-load check that GitHub runs on every pull request (`.github/workflows/check.yml`). |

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
