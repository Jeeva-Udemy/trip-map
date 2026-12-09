import 'dart:typed_data';

import 'package:flutter/widgets.dart';

// Web: pictures stay in memory while the page is open.
const persistent = false;
final _mem = <String, Uint8List>{};

Future<String> save(String id, Uint8List bytes) async {
  _mem['mem:$id'] = bytes;
  return 'mem:$id';
}

Future<void> delete(String path) async {
  _mem.remove(path);
}

Future<Uint8List?> read(String path) async => _mem[path];

Widget image(String path, {double? w, double? h, BoxFit fit = BoxFit.cover}) {
  final b = _mem[path];
  if (b == null) return SizedBox(width: w, height: h);
  return Image.memory(b, width: w, height: h, fit: fit);
}
