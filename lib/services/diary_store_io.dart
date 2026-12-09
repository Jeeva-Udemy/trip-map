import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

const persistent = true;

Future<Directory> _dir() async {
  final b = await getApplicationSupportDirectory();
  final d = Directory('${b.path}/diary');
  if (!await d.exists()) await d.create(recursive: true);
  return d;
}

Future<String> save(String id, Uint8List bytes) async {
  final f = File('${(await _dir()).path}/$id.jpg');
  await f.writeAsBytes(bytes, flush: true);
  return f.path;
}

Future<void> delete(String path) async {
  try {
    final f = File(path);
    if (await f.exists()) await f.delete();
  } catch (_) {}
}

Future<Uint8List?> read(String path) async {
  try {
    return await File(path).readAsBytes();
  } catch (_) {
    return null;
  }
}

Widget image(String path, {double? w, double? h, BoxFit fit = BoxFit.cover}) => Image.file(File(path),
    width: w, height: h, fit: fit, cacheWidth: 600, errorBuilder: (_, __, ___) => SizedBox(width: w, height: h));
