import 'dart:typed_data';

import 'kv_db_io.dart' if (dart.library.js_interop) 'kv_db_web.dart' as impl;

/// Where the app's bigger data lives: trips, saved-offline routes, the route / place cache and the upload
/// queue. SQLite on Android / iOS (sqflite), IndexedDB in the browser. Photos and videos waiting to be
/// sent are kept as files (blobs), never inside a value. SharedPreferences keeps only small settings.
abstract class KvDb {
  static Future<void> open() => impl.open();

  /// Every row: (store, key, json, time written in ms).
  static Future<List<(String, String, String, int)>> loadAll() => impl.loadAll();
  static Future<void> put(String st, String k, String v, int t) => impl.put(st, k, v, t);
  static Future<void> del(String st, String k) => impl.del(st, k);

  static Future<void> saveBlob(String id, Uint8List b) => impl.saveBlob(id, b);
  static Future<Uint8List?> readBlob(String id) => impl.readBlob(id);
  static Future<void> delBlob(String id) => impl.delBlob(id);
}
