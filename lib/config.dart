/// Central settings. Change the map style or routing server here only.
class AppConfig {
  /// Free vector map style, no API key needed (https://openfreemap.org).
  static const mapStyle = 'https://tiles.openfreemap.org/styles/liberty';

  /// Font used for labels drawn by the app (must exist in the style above).
  static const labelFont = ['Noto Sans Regular'];

  /// Free OSRM demo server: fine for testing, self-host for real users.
  static const osrmBase = 'https://router.project-osrm.org/route/v1/driving';

  /// Start position: Chennai.
  static const startLat = 13.0827;
  static const startLng = 80.2707;
  static const startZoom = 5.0;
}
