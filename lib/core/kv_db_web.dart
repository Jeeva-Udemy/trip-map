import 'dart:convert';
import 'dart:typed_data';

import 'package:idb_shim/idb_browser.dart';

// IndexedDB in the browser (no 5 MB localStorage limit). One object store for the rows, one for blobs.
Database? _db;
const _kv = 'kv', _bl = 'blobs';

Future<void> open() async {
  if (_db != null) return;
  _db = await idbFactoryBrowser.open('tour_guide', version: 1, onUpgradeNeeded: (VersionChangeEvent e) {
    final db = e.database;
    if (!db.objectStoreNames.contains(_kv)) db.createObjectStore(_kv);
    if (!db.objectStoreNames.contains(_bl)) db.createObjectStore(_bl);
  });
}

String _key(String st, String k) => '$st\u0001$k';

Future<List<(String, String, String, int)>> loadAll() async {
  final out = <(String, String, String, int)>[];
  final txn = _db!.transaction(_kv, idbModeReadOnly);
  await for (final c in txn.objectStore(_kv).openCursor(autoAdvance: true)) {
    final m = c.value;
    if (m is Map) out.add((m['st'].toString(), m['k'].toString(), m['v'].toString(), (m['t'] as num?)?.toInt() ?? 0));
  }
  await txn.completed;
  out.sort((a, b) => a.$4.compareTo(b.$4));
  return out;
}

Future<void> put(String st, String k, String v, int t) async {
  final txn = _db!.transaction(_kv, idbModeReadWrite);
  await txn.objectStore(_kv).put({'st': st, 'k': k, 'v': v, 't': t}, _key(st, k));
  await txn.completed;
}

Future<void> del(String st, String k) async {
  final txn = _db!.transaction(_kv, idbModeReadWrite);
  await txn.objectStore(_kv).delete(_key(st, k));
  await txn.completed;
}

Future<void> saveBlob(String id, Uint8List b) async {
  final txn = _db!.transaction(_bl, idbModeReadWrite);
  await txn.objectStore(_bl).put(base64Encode(b), id);
  await txn.completed;
}

Future<Uint8List?> readBlob(String id) async {
  final txn = _db!.transaction(_bl, idbModeReadOnly);
  final v = await txn.objectStore(_bl).getObject(id);
  await txn.completed;
  return v is String ? base64Decode(v) : null;
}

Future<void> delBlob(String id) async {
  final txn = _db!.transaction(_bl, idbModeReadWrite);
  await txn.objectStore(_bl).delete(id);
  await txn.completed;
}
