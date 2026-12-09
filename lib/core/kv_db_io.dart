import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

// SQLite (sqflite). Values bigger than ~400 KB (a trip with a long GPS track, a saved-offline route) go to a
// file next to the database and the row keeps a pointer: Android can't read rows bigger than 2 MB.
Database? _db;
late Directory _big, _blobs;
const _ptr = '@file:';

Future<void> open() async {
  if (_db != null) return;
  final base = await getApplicationSupportDirectory();
  _big = Directory('${base.path}/kv');
  _blobs = Directory('${base.path}/blobs');
  if (!await _big.exists()) await _big.create(recursive: true);
  if (!await _blobs.exists()) await _blobs.create(recursive: true);
  _db = await openDatabase('${await getDatabasesPath()}/tour_guide.db', version: 1, onCreate: (db, v) async {
    await db.execute('create table kv (st text not null, k text not null, v text not null, t integer not null, primary key (st, k))');
  });
}

String _fname(String st, String k) => '${st}_${k.codeUnits.fold<int>(7, (h, c) => (h * 31 + c) & 0x7fffffff)}_${k.length}.json';

Future<List<(String, String, String, int)>> loadAll() async {
  final out = <(String, String, String, int)>[];
  for (final r in await _db!.query('kv', orderBy: 't')) {
    final st = r['st'] as String, k = r['k'] as String;
    var v = r['v'] as String;
    if (v.startsWith(_ptr)) {
      try {
        v = await File('${_big.path}/${v.substring(_ptr.length)}').readAsString();
      } catch (_) {
        continue; // the file is gone: skip the row
      }
    }
    out.add((st, k, v, r['t'] as int));
  }
  return out;
}

Future<void> put(String st, String k, String v, int t) async {
  var stored = v;
  final f = File('${_big.path}/${_fname(st, k)}');
  if (v.length > 400000) {
    await f.writeAsString(v, flush: true);
    stored = '$_ptr${_fname(st, k)}';
  } else if (await f.exists()) {
    await f.delete();
  }
  await _db!.insert('kv', {'st': st, 'k': k, 'v': stored, 't': t}, conflictAlgorithm: ConflictAlgorithm.replace);
}

Future<void> del(String st, String k) async {
  await _db!.delete('kv', where: 'st = ? and k = ?', whereArgs: [st, k]);
  final f = File('${_big.path}/${_fname(st, k)}');
  if (await f.exists()) await f.delete();
}

String _safe(String id) => id.replaceAll(RegExp(r'[^\w.-]'), '_');

Future<void> saveBlob(String id, Uint8List b) async => File('${_blobs.path}/${_safe(id)}').writeAsBytes(b, flush: true);

Future<Uint8List?> readBlob(String id) async {
  final f = File('${_blobs.path}/${_safe(id)}');
  return await f.exists() ? f.readAsBytes() : null;
}

Future<void> delBlob(String id) async {
  final f = File('${_blobs.path}/${_safe(id)}');
  if (await f.exists()) await f.delete();
}
