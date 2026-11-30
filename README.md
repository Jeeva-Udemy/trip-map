# Tour Guide Map (Flutter + MapLibre)

One codebase → Android, iOS and Web. Everything is built by GitHub Actions,
so nothing needs to be installed on your laptop.

## Features
- Free vector map (OpenFreeMap, no API key)
- 21,777 tourist places from `Tourist_Places_DB.xlsx`, clustered
- Search by place / region / state, tap a place for details
- My location + road route to any place (free OSRM server)
- Offline map download for the visible area (Android & iOS only)

## Build on GitHub (no local install)
1. Create a new **public** repository on github.com (public = free unlimited Actions minutes, incl. macOS).
2. Click **Add file → Upload files**, drag in everything inside this folder
   (the `lib`, `assets`, `tool` folders and the files) and commit to `main`.
3. Click **Add file → Create new file**, type the name
   `.github/workflows/build.yml`, paste the contents of `build.yml` from this
   folder, and commit. The **Actions** tab starts the build automatically.
   (You can then delete the root `build.yml`; it's only a copy.)
4. **Settings → Pages → Source: GitHub Actions** (one time) so the web version is published.
   Then re-run the workflow. Site URL: `https://<your-username>.github.io/<repo-name>/`
5. Download results from the finished run's **Artifacts**:
   - `tour-guide-android-apk` → unzip, copy `app-release.apk` to your phone, install.
   - `tour-guide-ios-unsigned` → proves iOS compiles; installing on an iPhone
     needs signing (Apple Developer account).

## Edit the code in the browser
Open the repo and press `.` (full stop) to get VS Code in the browser.
Every commit to `main` rebuilds the apps.

## Updating places
`assets/places.geojson` was exported from `Tourist_Places_DB.xlsx` (Sheet1, active rows).
Re-export and replace that file when the sheet changes.

## Files
- `lib/main.dart` – app entry
- `lib/map_page.dart` – map, layers, search, route, offline UI
- `lib/places.dart` – loads and searches places
- `lib/routing.dart` – OSRM road routing
- `lib/offline.dart` – offline region download (mobile only)
- `lib/config.dart` – map style / routing server / start position
- `tool/setup_platforms.sh` – generates android/ios/web folders in CI and adds permissions
