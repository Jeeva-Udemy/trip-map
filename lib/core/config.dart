/// Settings passed in at build time (GitHub Actions secrets / variables),
/// so keys never appear in the source code.
///   --dart-define=BACKEND_URL=...           (your Neon Function URL, e.g. https://<branch>-api.compute....neon.tech/)
///   --dart-define=TT_PROXY=1                (TomTom through the backend; the TomTom key stays on the server)
///   --dart-define=PLACES_URL=...            (offline place search files, built by .github/workflows/places.yml)
///   --dart-define=GOOGLE_WEB_CLIENT_ID=...  (OAuth client ID, type "Web application")
///   --dart-define=GOOGLE_IOS_CLIENT_ID=...  (OAuth client ID, type "iOS", optional)
class Cfg {
  static const tomtomKey = String.fromEnvironment('TOMTOM_KEY'); // leave empty: use the backend proxy
  /// '1' = TomTom maps, traffic and routes go through the backend (the key stays on the server).
  static const ttProxy = String.fromEnvironment('TT_PROXY') == '1';
  static const backendUrl = String.fromEnvironment('BACKEND_URL');

  /// Offline place search files (GitHub Pages of the data repository), e.g. https://jeeva-udemy.github.io/trip-map-places/
  static const placesUrl = String.fromEnvironment('PLACES_URL');
  static const googleWebClientId = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');
  static const googleIosClientId = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');
  static const appVer = '2026.12.09-flutter'; // fallback; the real version comes from pubspec ([AppInfo])

  /// Fonts for labels drawn on the map (served free by OpenFreeMap).
  static const glyphs = 'https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf';
  static const fontRegular = ['Noto Sans Regular'];
  static const fontBold = ['Noto Sans Bold'];
}

/// The installed app's version (pubspec "version", read with package_info_plus at start).
class AppInfo {
  static String version = Cfg.appVer;
}
