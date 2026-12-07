import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

const persistent = true;
Directory? _d;

Future<Directory> _dir() async {
  if (_d != null) return _d!;
  final b = await getApplicationSupportDirectory();
  final d = Directory('${b.path}/places');
  if (!await d.exists()) await d.create(recursive: true);
  return _d = d;
}

// file name: <id>@<hash>.gz  (a new hash = a newer version of the same area)
String _id(String fileName) => fileName.split('@').first;

Future<String?> read(String id, String hash) async {
  try {
    final f = File('${(await _dir()).path}/$id@$hash.gz');
    if (!await f.exists()) return null;
    return utf8.decode(gzip.decode(await f.readAsBytes()));
  } catch (_) {
    return null;
  }
}

Future<int> write(String id, String hash, String txt) async {
  try {
    await delete(id); // older versions of this area
    final bytes = gzip.encode(utf8.encode(txt));
    await File('${(await _dir()).path}/$id@$hash.gz').writeAsBytes(bytes, flush: true);
    return bytes.length;
  } catch (_) {
    return 0;
  }
}

Future<void> delete(String id) async {
  try {
    await for (final f in (await _dir()).list()) {
      if (f is File && _id(f.uri.pathSegments.last) == id) await f.delete();
    }
  } catch (_) {}
}

Future<Map<String, int>> sizes() async {
  final out = <String, int>{};
  try {
    await for (final f in (await _dir()).list()) {
      if (f is File) out[_id(f.uri.pathSegments.last)] = (out[_id(f.uri.pathSegments.last)] ?? 0) + await f.length();
    }
  } catch (_) {}
  return out;
}

Future<void> clear() async {
  try {
    final d = await _dir();
    await d.delete(recursive: true);
    _d = null;
  } catch (_) {}
}
