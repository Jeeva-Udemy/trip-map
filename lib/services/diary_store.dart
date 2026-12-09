import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import 'diary_store_io.dart' if (dart.library.js_interop) 'diary_store_web.dart' as impl;

/// Where the photo-diary pictures are kept: the app's own folder on Android / iOS,
/// in memory on the web (until the page is closed).
abstract class DiaryStore {
  static bool get persistent => impl.persistent;
  static Future<String> save(String id, Uint8List bytes) => impl.save(id, bytes);
  static Future<void> delete(String path) => impl.delete(path);
  static Future<Uint8List?> read(String path) => impl.read(path);
  static Widget image(String path, {double? w, double? h, BoxFit fit = BoxFit.cover}) => impl.image(path, w: w, h: h, fit: fit);
}
