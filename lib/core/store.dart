import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Simple persistent key/value storage (replaces localStorage + IndexedDB of the web app).
class Store {
  static late SharedPreferences _sp;
  static Future<void> init() async {
    _sp = await SharedPreferences.getInstance();
  }

  // ---- "localStorage" ----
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

  // ---- "IndexedDB" object stores: t (media), d (saved offline), r (routes/places cache), trips, q (queue) ----
  static String _k(String st, String k) => 'db:$st:$k';

  static dynamic get(String st, String k) {
    final s = _sp.getString(_k(st, k));
    if (s == null) return null;
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  static Future<void> put(String st, String k, dynamic v) async {
    try {
      await _sp.setString(_k(st, k), jsonEncode(v));
      if (st == 'r') _touch(k);
    } catch (_) {
      // storage full: drop the oldest cache entries and try once more
      if (st == 'r') {
        _evict(50);
        try {
          await _sp.setString(_k(st, k), jsonEncode(v));
        } catch (_) {}
      }
    }
  }

  static Future<void> del(String st, String k) async {
    await _sp.remove(_k(st, k));
  }

  static List<dynamic> all(String st) {
    final p = 'db:$st:';
    final out = <dynamic>[];
    for (final k in _sp.getKeys()) {
      if (!k.startsWith(p)) continue;
      final s = _sp.getString(k);
      if (s == null) continue;
      try {
        out.add(jsonDecode(s));
      } catch (_) {}
    }
    return out;
  }

  static List<String> keys(String st) {
    final p = 'db:$st:';
    return _sp.getKeys().where((k) => k.startsWith(p)).map((k) => k.substring(p.length)).toList();
  }

  // keep the route / place cache from growing without limit
  static const _max = 400;
  static void _touch(String k) {
    final idx = (_sp.getStringList('idx:r') ?? <String>[])..remove(k);
    idx.add(k);
    if (idx.length > _max) {
      for (final old in idx.take(idx.length - _max)) {
        _sp.remove(_k('r', old));
      }
      idx.removeRange(0, idx.length - _max);
    }
    _sp.setStringList('idx:r', idx);
  }

  static void _evict(int n) {
    final idx = _sp.getStringList('idx:r') ?? <String>[];
    final drop = idx.take(n).toList();
    for (final k in drop) {
      _sp.remove(_k('r', k));
    }
    _sp.setStringList('idx:r', idx.skip(drop.length).toList());
  }
}
