import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

import 'kv_db.dart';

/// App storage.
///  * Small settings ("ls") stay in SharedPreferences.
///  * The bigger data — buckets t (media), d (saved offline routes), r (route / place cache), trips, q (upload
///    queue) — live in SQLite (IndexedDB on the web) through [KvDb]. They are loaded into memory once at start,
///    so reads stay synchronous; writes go to memory at once and to the database in the background.
///  * Photos / videos waiting to be uploaded are files ([putBlob]); queue items only keep their ids.
class Store {
  static late SharedPreferences _sp;
  // bucket → key → JSON text (decoded on every read, like before, so callers can't change a stored value by
  // accident); a LinkedHashMap keeps write order (oldest first) for the cache limit
  static final _m = <String, LinkedHashMap<String, String>>{};
  static bool _db = false;

  static Future<void> init() async {
    _sp = await SharedPreferences.getInstance();
    try {
      await KvDb.open();
      for (final (st, k, v, _) in await KvDb.loadAll()) {
        _b(st)[k] = v;
      }
      _db = true;
      await _migrate();
    } catch (_) {
      // no database (very old browser / private mode): keep everything in SharedPreferences like before
      _db = false;
      _m.clear();
      for (final k in _sp.getKeys()) {
        if (!k.startsWith('db:')) continue;
        final i = k.indexOf(':', 3);
        if (i < 0) continue;
        final s = _sp.getString(k);
        if (s != null) _b(k.substring(3, i))[k.substring(i + 1)] = s;
      }
    }
  }

  /// One-time move of the old "db:<bucket>:<key>" SharedPreferences entries into the database.
  static Future<void> _migrate() async {
    final old = _sp.getKeys().where((k) => k.startsWith('db:')).toList();
    if (old.isEmpty) return;
    final order = _sp.getStringList('idx:r') ?? const <String>[];
    var t0 = DateTime.now().millisecondsSinceEpoch - old.length;
    // cache entries keep their old LRU order
    old.sort((a, b) => order.indexOf(a.split(':').skip(2).join(':')).compareTo(order.indexOf(b.split(':').skip(2).join(':'))));
    for (final k in old) {
      final i = k.indexOf(':', 3);
      final s = _sp.getString(k);
      if (i > 0 && s != null) {
        final st = k.substring(3, i), key = k.substring(i + 1);
        _b(st)[key] = s;
        try {
          await KvDb.put(st, key, s, t0++);
        } catch (_) {}
      }
      await _sp.remove(k);
    }
    await _sp.remove('idx:r');
  }

  static LinkedHashMap<String, String> _b(String st) => _m.putIfAbsent(st, () => LinkedHashMap<String, String>());
  static dynamic _dec(String? s) {
    if (s == null) return null;
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  // ---- small settings ("localStorage") ----
  static dynamic ls(String k) {
    final s = _sp.getString('ls:$k');
    if (s == null) return null;
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  static void lsSet(String k, dynamic v) {
    if (v == null) {
      _sp.remove('ls:$k');
    } else {
      _sp.setString('ls:$k', jsonEncode(v));
    }
  }

  // ---- buckets ----
  static dynamic get(String st, String k) => _dec(_m[st]?[k]);

  // ---- road data (routes, road distances): fetched again once old, because roads change ----
  /// Saved road data older than this is fetched again when online; offline any age is used.
  static const roadTtl = 7 * 86400000;

  /// The saved road data for [k]: null when there is none, or when [online] and it is older than [roadTtl]
  /// (also data saved before it had a date: its age is unknown).
  static dynamic getRoad(String k, {required bool online}) {
    final v = get('r', k);
    if (v is Map && v.containsKey('_t') && v.containsKey('v')) {
      final t = v['_t'];
      if (online && (t is! num || DateTime.now().millisecondsSinceEpoch - t > roadTtl)) return null;
      return v['v'];
    }
    return online ? null : v;
  }

  static Future<void> putRoad(String k, dynamic v) => put('r', k, {'_t': DateTime.now().millisecondsSinceEpoch, 'v': v});

  static Future<void> put(String st, String k, dynamic v) async {
    final s = jsonEncode(v);
    final b = _b(st)
      ..remove(k) // re-insert: now the newest
      ..[k] = s;
    if (st == 'r' && b.length > _max) {
      for (final old in b.keys.take(b.length - _max).toList()) {
        b.remove(old);
        _del(st, old);
      }
    }
    try {
      if (_db) {
        await KvDb.put(st, k, s, DateTime.now().millisecondsSinceEpoch);
      } else {
        await _sp.setString('db:$st:$k', s);
      }
    } catch (_) {}
  }

  static Future<void> del(String st, String k) async {
    _m[st]?.remove(k);
    await _del(st, k);
  }

  static Future<void> _del(String st, String k) async {
    try {
      if (_db) {
        await KvDb.del(st, k);
      } else {
        await _sp.remove('db:$st:$k');
      }
    } catch (_) {}
  }

  /// Every value of one bucket (only that bucket is read, not every stored key).
  static List<dynamic> all(String st) => [for (final s in _m[st]?.values ?? const <String>[]) _dec(s)];
  static List<String> keys(String st) => List.of(_m[st]?.keys ?? const <String>[]);

  // the route / place cache keeps the newest 400 entries
  static const _max = 400;

  // ---- files waiting to be uploaded ----
  static Future<void> putBlob(String id, Uint8List bytes) => KvDb.saveBlob(id, bytes);
  static Future<Uint8List?> readBlob(String id) => KvDb.readBlob(id);
  static Future<void> delBlob(String id) async {
    try {
      await KvDb.delBlob(id);
    } catch (_) {}
  }

  static bool get hasDb => _db;
}
