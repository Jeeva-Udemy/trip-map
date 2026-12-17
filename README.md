# Tour Guide — Flutter + MapLibre (Android · iOS · Web)

A port of every feature in the Tour Guide web app (`index.html`) to one Flutter codebase.
The backend is **Neon Postgres + a Neon Function** (`neon/`), which replaced the Google Sheet + Apps Script
backend (kept, commented out, in `backend/Code.gs`). Trips are still backed up to each user's own Google Drive,
so they sync between the web app and this app.
Everything is built by GitHub Actions — nothing to install on your laptop.

## Features (same as index.html)
- Sign in with Google (Drive backup of trips) or continue as guest; day / night theme
- Map tab: Start (📍 my location) → up to 5 stops (reorder / remove) → Destination, Go, Swap, Reset
- Search-as-you-type: popular Indian towns, states, seasonal places, your recent searches and trips,
  the place database and community places; typo tolerant; live TomTom / Photon results
- “Not the right place?” alternatives; far-away start warning
- Tourist places from our database first, then OpenStreetMap + Wikipedia + TomTom together
  (live source status), community and private places merged in, results saved back to the database
- Up to 3 road routes with live traffic (TomTom) or OSRM, time bubbles, tap a route to choose it,
  refresh with traffic, legs through stops, Car / Train / Bus / Bike options with estimates and links
- Trip order (nearest-next), numbered markers, road route through all places, multi-day split
  (auto-plan + move a place to another day), day colours and day filters, busy-day warning
- To visit / Visited (undo) / Choose (re-plan with the selected places)
- Distances by road from the entry point, or from you while tracking
- Place details: photos (Wikipedia, Commons, community uploads), description, videos,
  entry fee and best time (report → admin review), ways to get there (walk, cycle, bike, car, train, bus)
- GPS tracking & turn-by-turn: blue direction arrow, map turns to your direction of travel while navigating
  (Google-Maps style), automatic re-routing to the fastest route after a missed turn, a check every 5 minutes
  for a faster route, “You reached …” → mark viewed, screen kept awake
- 🎬 Trip video (map button): Travel-Animator-style MP4 — the route draws itself while a car / bike / plane / walker
  travels it, places pop up, then a summary. 9:16, 1:1 or 16:9, 10–30 s, HD or Full HD, satellite or map.
  Share / save to gallery on phones, download on the web (Chrome, Edge, Safari 16.4+)
- Save offline: road route, places, photos and map tiles (tiles on Android / iOS)
- Map types: Map / Satellite with names / Hybrid; OpenStreetMap(Esri) or TomTom maps, Google's map for admins; traffic layer
- Set start on map, open the trip in Google Maps (split by day / 10 stops)
- Trip tab: profile & backup status, plan by dates + destination + radius, tick places, your trips
  (open / finish / delete with undo), seasonal ideas, my place suggestions
- History: completed trips, places covered / missed, distance, reopen / delete; trips auto-finish after their dates
- Suggest a place: drop a pin or use your location, name, category, public/private, description,
  entry fee, best time, up to 6 photos + 2 videos, offline queue
- Help & Support: problem / question / idea / feedback, screenshot, device details, your messages & replies, FAQ
- Admin (admins only): pending / approved / rejected requests with edit + approve / reject / delete,
  live places hide / show, rentals / guides / gate passes per location, place database (add a whole area, search, hide / show), support inbox with replies

## New features (December 2026)
**Navigation** — spoken turn-by-turn in English / Tamil / Hindi (1 km, 300 m, at the turn; 🔊 on the navigation
screen, long-press for settings) · navigation keeps running with the screen off (Android foreground service,
iOS background location) · speed and speed-limit sign with an over-limit warning (OSRM maxspeed / TomTom) ·
Waze-style hazard reports (speed breaker, pothole, police, accident, water) with a warning ~300 m before ·
avoid tolls / highways / ferries · petrol, CNG and EV chargers within 2 km of the road (tap Go for a detour) ·
"Next stop" widget on the Android home screen.
**Trip planning** — opening hours (OpenStreetMap) with closed days planned around · arrive / leave times per place,
sunrise and sunset spots at the right time (⋯ → day start time) · 💰 budget (fuel, fees, food, stay, tolls, split per
person) · 🏨 stay / 🍽 eat near each night's last stop · weather and rain warnings per day (Open-Meteo) ·
ready-made trips curated by admins.
**Rentals, guides, gate passes** — Admin → Rentals & guides: bike / car rental shops with their vehicles and rent, guides,
and places that must be booked before the visit (contact, address, opening hours, how far around they apply).
The exact spot is chosen on a map (pin in the middle, its address is filled in: TomTom, else OpenStreetMap). Mobile and
vehicle registration numbers are checked in the app and on the server (`lib/core/validate.dart`, `neon/functions/api.ts`). Travellers see
them on trips there; gate passes also show a pop-up when the trip is saved and again when the time to book is nearly over,
until “I have booked this” is ticked (table `local_services`, `neon/sql/008_local_services.sql`).
**Social** — group trips (share a trip with a 👥 group, vote 👍 / 👎, see who reached which stop) · 🆘 live trip link
for WhatsApp (no app needed, ends with the trip) · meet-up point · group expense split.
**Content** — 1–5 star reviews (Admin → ⭐ Reviews) that also rank the planner's results · 📷 photo diary pinned by the
photos' GPS, used as stops in the trip video · contributor points and badges · audio guide (🔊 Listen) ·
search in Tamil / Hindi (re-run the "Offline place files" workflow once to add the other-language names).
**Offline & maps** — re-routing with no signal on the roads saved around the route (saved with "⬇ Save offline" and
when navigation starts) · 🗺️ Download regions (whole states: map + place search) · elevation profile under the
routes · ⛰️ hills (shaded relief on phones, 3D terrain in the browser).
Not done: Android Auto / CarPlay — they need native car-screen code and Google / Apple approval (CarPlay navigation
needs an Apple entitlement); the iOS home-screen widget needs a WidgetKit extension target in Xcode.

## One-time setup

### 1. Repository
1. Create a **public** GitHub repository (public = free Actions minutes, incl. macOS for iOS).
2. **Add file → Upload files**: everything in this folder (`lib`, `tool`, `backend`, `pubspec.yaml`,
   `analysis_options.yaml`, `.gitignore`, `README.md`). Commit to `main`.
3. **Add file → Create new file**, name `.github/workflows/build.yml`, paste the contents of `build.yml`, commit.

### 2. Secrets and variables (Settings → Secrets and variables → Actions)
| Type | Name | Value |
|---|---|---|
| Secret | `ANDROID_KEYSTORE_B64` | base64 of your **upload keystore** (.jks) — signs the Play Store bundle and the APK. The old `keystore_base64.txt` still works (read as a debug-style keystore) |
| Secret | `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`, `ANDROID_STORE_PASSWORD` | the upload key's alias and passwords (leave out for the old keystore) |
| Variable | `BACKEND_URL` | your Neon Function URL (from the backend workflow) |
| Variable | `TT_PROXY` | `1` — TomTom goes through the backend, the key is not in the app |
| Variable | `GOOGLE_WEB_CLIENT_ID` | your Google OAuth client ID (from `config.js`) |
| Variable | `GOOGLE_IOS_CLIENT_ID` | optional, only if you make an iOS client |

### 3. Google Cloud Console → APIs & Services → Credentials (same project as the web client)
- **Create credentials → OAuth client ID → Android**
  - Package name: `com.jeeva.tourguide.flutter_map_app`
  - SHA-1: `DD:72:CE:61:6C:27:0F:D3:8C:6B:43:76:28:F9:4E:89:78:F2:36:6D`
- Web client → **Authorized JavaScript origins** must include `https://<your-user>.github.io`
  (already there if your old web app runs on GitHub Pages).
- iOS (optional): OAuth client type iOS, bundle ID `com.jeeva.tourguide.flutterMapApp`.

### 4. Backend on Neon (database + API)
1. **Add file → Create new file** `.github/workflows/backend.yml`, paste the contents of `backend.yml`.
2. Secrets: `NEON_API_KEY` (Neon Console → Account settings → API keys), `APP_SECRET` (a long random string,
   e.g. the output of `openssl rand -hex 32`; signs the app passes and video tickets), `TOMTOM_KEY` (optional),
   `RAZORPAY_KEY_ID` / `RAZORPAY_KEY_SECRET` / `RAZORPAY_WEBHOOK_SECRET` (optional, trip video payments: Razorpay
   Dashboard → Webhooks → URL `<BACKEND_URL>/rzp-webhook`, event `payment_link.paid`, the same secret).
   Variables: `NEON_PROJECT_ID` (Neon → Settings → General), `ADMIN_EMAILS`, `GOOGLE_CLIENT_IDS`
   (web + Android client IDs, comma separated).
3. Actions → **Deploy backend (Neon)** → Run workflow → tick **Import** the first time
   (loads `neon/data/*.csv`; safe to repeat). It creates the tables, deploys the function and prints its URL.
4. Put that URL in the `BACKEND_URL` variable, set variable `TT_PROXY` = `1`, and re-run **Build Android, Web & iOS**.
5. Optional: export the other Google Sheet tabs (Requests, Places, Fees, Support) as CSV into `neon/data/`
   named `requests.csv`, `places.csv`, `fees.csv`, `support.csv` and run the import again.

### 4b. Google map for admins (optional)
1. Google Cloud Console: a project with **billing** (country India), **Map Tiles API**, **Places API (New)** and **Routes API** enabled.
2. Create an **API key**: API restriction = only these three, application restriction = None (the server uses it, and the
   key never leaves it). Set a daily quota for 2D tiles and a budget alert.
3. GitHub secret `GOOGLE_MAPS_KEY`; optional variable `GOOGLE_TILES_PER_DAY` (default 3000 for all admins together).
4. Actions → **Deploy backend (Neon)**, then open `<BACKEND_URL>/gm-check`: it says whether it works, or what to fix.
5. In the app, as an admin: Map → Layers → Map source → **Google**.

With the Google map on, admins also get Google's search suggestions (map search box), rating / hours / photos (place
details) and routes with live traffic (route options, car and two-wheeler). They are shown only: never saved in trips, recent
searches or the database, and not used for voice navigation (Google's terms). Limits per 24 hours for all admins together are in
`GM_DATA` in `neon/functions/api.ts` (2000 suggestions, 200 places, 200 photos, 1000 routes, 200 two-wheeler routes).

Not for offline maps or the location picker: Google's terms don't allow storing its map or copying places from it.

### 5. GitHub Pages
Settings → Pages → Source: **GitHub Actions**, then re-run the workflow.
Web app: `https://<your-user>.github.io/<repo-name>/`

### 6. Offline place search (Google-Maps-like search for shops, colleges, grounds…)
Places come from **Overture Maps** (free, open data). A monthly job cuts them into small area files and
publishes them on the GitHub Pages of a **second, public repository**; the app downloads only the areas it searches.
1. Create a new **public** repository, e.g. `trip-map-places` (leave it empty).
2. GitHub → your picture → Settings → Developer settings → **Fine-grained tokens** → Generate:
   repository access **Only select repositories → trip-map-places**, permission **Contents: Read and write**.
3. In **this** repository (Settings → Secrets and variables → Actions):
   secret `PLACES_DEPLOY_TOKEN` = that token; variable `PLACES_REPO` = `<your-user>/trip-map-places`;
   optional variable `PLACES_REGION` = `tamilnadu`, `south` (default) or `india`.
4. Actions → **Place files** → Run workflow (tick *dry run* first to see the counts and sizes in the run summary).
5. In `trip-map-places`: Settings → Pages → Source **Deploy from a branch** → branch `gh-pages`, folder `/ (root)`.
6. Variable `PLACES_URL` = `https://<your-user>.github.io/trip-map-places/` (lower-case user name), then re-run
   **Build Android, Web & iOS**. The job then refreshes the files on the 3rd of every month by itself.

### 7. Platform folders and pubspec.lock (once)
Actions → **Generate platform folders** → Run workflow. Download the `platform-folders` artifact, unzip it into
this folder and commit `android/`, `ios/` and `pubspec.lock`. Builds then use the committed folders (the setup
script only adds what is missing).

### 8. Google Play
- Make an upload key once (`keytool -genkey -v -keystore upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload`),
  put `base64 -w0 upload.jks` in `ANDROID_KEYSTORE_B64` and the alias / passwords in the three secrets above.
- Upload `app-release.aab` (artifact `tour-guide-android-aab`) in Play Console. The build number is the workflow
  run number, so every build can be uploaded.
- Google sign-in: add the SHA-1 of the upload key **and** of Play's *App signing key* (Play Console → Setup →
  App integrity) to the Android OAuth client.

## Getting the apps
Actions → latest run → **Artifacts**:
- `tour-guide-android-aab` → the bundle for Google Play.
- `tour-guide-android-apk` → unzip, copy `app-release.apk` to the phone, install.
- `tour-guide-ios-unsigned` → proves iOS builds; installing on an iPhone needs an Apple Developer account.

If the **Check code** step shows errors, copy them from the log and send them to Claude to fix.

## Code map
- `lib/main.dart` – start-up, bottom tabs
- `lib/state/` – everything the app knows and does (`app_state.dart`, `trips.dart`, `search.dart`, `nav.dart`)
- `lib/services/` – geocoding, places, routing, train/bus, details, autocomplete, backend, auth, map style, offline tiles
- `lib/ui/` – map, panel, place details, trip / history / admin / suggest / help / login screens
- `lib/core/` – models (same JSON as the web app), storage, helpers, static data (towns, states, seasonal places)
- `lib/services/trip_video.dart` – draws the trip video frames; `video_sink*.dart` – MP4 encoding (phone / web)
- `tool/setup_platforms.sh` – creates android/ios/web folders in CI and adds permissions
- `tool/web/trip_video.js` – web video encoder (WebCodecs + mp4-muxer), copied into `web/` by the setup script
- `neon/` – backend: `functions/api.ts` (API), `neon.ts` (config), `sql/` (tables), `scripts/` (migrate / import), `data/` (CSV to import);
  `sql/005_features.sql` – hazards, ready-made trips, group trips / votes / expenses, live links, reviews
- `lib/services/voice.dart` (spoken directions, audio guide), `hazards.dart`, `offline_router.dart`, `bg_location.dart`,
  `opening_hours.dart`, `day_plan.dart` (time plan, sun, weather), `budget.dart`, `templates.dart`, `group_trip.dart`,
  `live_share.dart`, `reviews.dart`, `photo_diary.dart`, `elevation.dart`, `home_widget_svc.dart`, `map_extras.dart`
- `tool/places/build_places.py` + `.github/workflows/places.yml` – monthly offline place files (Overture Maps);
  `lib/services/place_files.dart` – on-phone place search; `picks.dart` – learning from what users pick
- `lib/core/store.dart` + `kv_db*.dart` – storage: small settings in SharedPreferences, trips / routes / caches /
  upload queue in SQLite (IndexedDB on the web), queued photos as files; `log.dart` – log ring buffer + crash reports
- `test/` (Flutter unit tests) and `neon/test/` (SQL tests on an in-memory Postgres) — run in CI

## Where every secret lives
| What | Where it is kept | In the app? |
|---|---|---|
| Database password (`DATABASE_URL`) | Neon only — injected into the function; the workflow fetches it at run time and masks it | Never |
| `NEON_API_KEY` | GitHub secret | Never |
| TomTom key | GitHub secret → function environment (`/tt/` proxy adds it) | Never |
| `GOOGLE_MAPS_KEY` (admins' Google map) | GitHub secret → function environment (`/gm/` proxy adds it, admins only) | Never |
| Admin emails | GitHub variable → function environment | Never |
| Android upload key | GitHub secrets `ANDROID_KEYSTORE_B64` + alias / passwords (written to `android/key.properties` during the build, then deleted) | Never |
| `APP_SECRET` (signs app passes and video tickets) | GitHub secret → function environment | Never |
| Google OAuth client IDs | GitHub variables (public identifiers by design, not secrets) | Yes (by design) |
| Backend URL | GitHub variable (public endpoint) | Yes (by design) |

The function checks the Google sign-in token on every write, only accepts your client IDs, keeps admin
actions server-side and uses parameterised SQL. Trip videos are counted on the server before they are made
(signed ticket; Save / Share need it), payments are confirmed by a signed Razorpay webhook. Places sent by the
app wait as candidates (admin review or 3 different people). The TomTom proxy needs a signed 12-hour app pass and
counts use in Postgres. Photos of approved places are public; suggestion and support photos only for their sender
and admins. Browsers are only allowed from `ALLOWED_ORIGINS`, and unexpected errors return a generic message.
