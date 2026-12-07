import 'place_disk_io.dart' if (dart.library.js_interop) 'place_disk_web.dart' as impl;

/// Where downloaded place files are kept: the app's own folder on Android / iOS (gzip-compressed),
/// nowhere on the web (the browser's own cache is used instead).
abstract class PlaceDisk {
  static bool get persistent => impl.persistent;
  static Future<String?> read(String id, String hash) => impl.read(id, hash);

  /// Saves the file and returns its size on the phone (bytes).
  static Future<int> write(String id, String hash, String txt) => impl.write(id, hash, txt);
  static Future<void> delete(String id) => impl.delete(id);

  /// id → bytes on the phone.
  static Future<Map<String, int>> sizes() => impl.sizes();
  static Future<void> clear() => impl.clear();
}
