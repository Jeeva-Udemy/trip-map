import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/config.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'net.dart';
import 'place_disk.dart';

/// One place from the offline place files.
class PFPlace {
  final String n, c, ar; // name, category, area (town)
  final double a, o;
  final List<String> t; // name words, normalised

  /// The name in other languages (Tamil, Hindi…), '|' separated: "மதுரை|मदुरै".
  final String alt;
  late final List<String> arw = ar.isEmpty ? const [] : PlaceFiles.words(ar); // area words, made when first needed
  late final List<List<String>> altw =
      alt.isEmpty ? const [] : alt.split('|').where((x) => x.isNotEmpty).map(PlaceFiles.words).where((x) => x.isNotEmpty).toList();
  PFPlace(this.n, this.c, this.a, this.o, this.ar, [this.alt = '']) : t = PlaceFiles.words(n);
}

/// A search result.
class PFHit {
  final PFPlace p;
  final double score, nameMatch, km;
  PFHit(this.p, this.score, this.nameMatch, this.km);
  String get label => [p.n, if (p.ar.isNotEmpty && p.ar.toLowerCase() != p.n.toLowerCase()) p.ar].join(', ');
}

class _Tile {
  final String id, hash;
  final double s, w, n, e;
  final int count, bytes;
  _Tile(this.id, this.s, this.w, this.n, this.e, this.count, this.bytes, this.hash);
  bool hits(double s2, double w2, double n2, double e2) => s < n2 && n > s2 && w < e2 && e > w2;
  double kmTo(double a, double o) {
    final ca = a.clamp(s, n).toDouble(), co = o.clamp(w, e).toDouble();
    return hav(a, o, ca, co);
  }
}

List<PFPlace> _parse(String txt) {
  final p = (jsonDecode(txt) as Map)['p'] as List;
  return [
    for (final r in p)
      PFPlace(r[0] as String, r[1] as String, (r[2] as num) / 1e5, (r[3] as num) / 1e5, r.length > 4 ? (r[4] ?? '') as String : '',
          r.length > 5 ? (r[5] ?? '') as String : ''),
  ];
}

/// Offline place search, like Google Maps search but on the phone.
///
/// The places of India (Overture Maps, free open data) are cut into small area files, published on a website
/// (see tool/places/build_places.py and .github/workflows/places.yml). The app downloads only the areas
/// around the search, keeps them on the phone (about 50 MB at most, least-used areas removed first),
/// and searches them with spelling mistakes allowed ("prime turff dharmapri" finds Prime Turf, Dharmapuri).
class PlaceFiles {
  static String get base {
    final u = Cfg.placesUrl.trim();
    return u.isEmpty ? '' : (u.endsWith('/') ? u : '$u/');
  }

  static bool get on => base.isNotEmpty;

  /// Most the saved area files may take on the phone (MB); downloaded regions don't count.
  static int get capMb => toI(Store.ls('pfcap') ?? 50);

  static List<_Tile>? _tiles;
  static Map<String, dynamic> _man = {};
  static int _manT = 0;
  static Future<void>? _manJob;

  // areas in memory (most recently used last); at most ~250,000 places
  static final _mem = LinkedHashMap<String, List<PFPlace>>();
  static final Map<String, Future<List<PFPlace>?>> _loading = {};
  static const _memMax = 250000;

  // towns: name words → (lat, lng); the Tamil / Hindi names of a town are extra entries with its English name
  static List<(List<String>, String, double, double, bool)>? _towns;

  static String get release => toS(_man['release']);
  static int get placesTotal => toI(_man['places']);
  static int get bytesTotal => toI(_man['bytes']);
  static String get attribution => toS(_man['attribution']);

  // ------------------------------------------------------------------ words
  static const _skip = {'the', 'of', 'and', 'in', 'near', 'at', 'a', 'an', 'to'};
  static const _abbr = {
    'govt': 'government', 'gov': 'government', 'gvt': 'government', 'clg': 'college', 'coll': 'college',
    'hosp': 'hospital', 'hsptl': 'hospital', 'rd': 'road', 'st': 'street', 'stn': 'station', 'rly': 'railway',
    'univ': 'university', 'sch': 'school', 'hr': 'higher', 'sec': 'secondary', 'apt': 'apartments', 'mkt': 'market',
    'kovil': 'koil', 'temple': 'koil', 'nagara': 'nagar', 'ngr': 'nagar', 'bus': 'bus', 'stand': 'stand', 'bnk': 'bank',
  };

  /// Letters kept in words: a–z, digits, Tamil and Devanagari (Hindi) — so "மதுரை" or "मदुरै" finds Madurai.
  static final _nonWord = RegExp(r'[^a-z0-9\u0B80-\u0BFF\u0900-\u097F]+');

  static List<String> words(String s) {
    final out = <String>[];
    for (final w0 in s.toLowerCase().replaceAll('&', ' and ').split(_nonWord)) {
      if (w0.isEmpty || _skip.contains(w0)) continue;
      out.add(_abbr[w0] ?? w0);
    }
    return out;
  }

  /// Indian names are spelt many ways: Annapoorna / Anapurna, Thiruvannamalai / Tiruvannamalai, Pazhani / Palani.
  /// The "sound skeleton" makes those the same.
  static const _snd = [
    ('oo', 'u'), ('ee', 'i'), ('aa', 'a'), ('ou', 'u'), ('th', 't'), ('dh', 'd'), ('bh', 'b'), ('kh', 'k'),
    ('gh', 'g'), ('ph', 'f'), ('sh', 's'), ('zh', 'l'), ('w', 'v'), ('y', 'i'),
  ];
  static final _dbl = RegExp(r'(.)\1+');
  static final _sk = <String, String>{};
  static String skel(String s) {
    final c = _sk[s];
    if (c != null) return c;
    var x = s;
    for (final r in _snd) {
      x = x.replaceAll(r.$1, r.$2);
    }
    x = x.replaceAllMapped(_dbl, (m) => m[1]!);
    if (_sk.length > 50000) _sk.clear();
    return _sk[s] = x;
  }

  /// How well query word [q] matches name word [t] (0..1); spelling mistakes allowed.
  static double _wm(String q, String t) {
    final r = _wm0(q, t);
    if (r >= .85 || q.length < 4) return r;
    final sq = skel(q), st = skel(t);
    if (sq == st) return .85;
    if (sq.length >= 4 && st.startsWith(sq)) return math.max(r, .8);
    if (sq.length >= 4 && (sq.length - st.length).abs() <= 1 && sq[0] == st[0] && osa(sq, st, 1) <= 1) return math.max(r, .75);
    return r;
  }

  static double _wm0(String q, String t) {
    if (q == t) return 1;
    if (q.length >= 2 && t.startsWith(q)) return .9; // still typing
    if (t.length >= 4 && q.startsWith(t)) return .75;
    if (q.length >= 4 && (q.length - t.length).abs() <= 2 && q[0] == t[0]) {
      final d = osa(q, t, q.length <= 5 ? 1 : 2);
      if (d <= (q.length <= 5 ? 1 : 2)) return .85 - .1 * d;
    }
    return 0;
  }

  /// Share of the query words found in the name (or its Tamil / Hindi name), and at a lower weight the area.
  static double nameMatch(List<String> q, PFPlace p) {
    var best = _nameMatch(q, p, p.t);
    for (final a in p.altw) {
      if (best >= 1) break;
      final m = _nameMatch(q, p, a);
      if (m > best) best = m;
    }
    return best;
  }

  static double _nameMatch(List<String> q, PFPlace p, List<String> pt) {
    if (q.isEmpty) return 0;
    var sum = 0.0, inName = 0;
    for (final w in q) {
      var b = 0.0;
      for (final t in pt) {
        final m = _wm(w, t);
        if (m > b) b = m;
        if (b == 1) break;
      }
      if (b > 0) inName++;
      if (b < 1 && p.ar.isNotEmpty) {
        for (final t in p.arw) {
          final m = _wm(w, t) * .85;
          if (m > b) b = m;
        }
      }
      sum += b;
    }
    // written together or apart: "sri rangam" = "Srirangam"
    final joined = q.length != pt.length &&
        pt.isNotEmpty &&
        q.first[0] == pt.first[0] &&
        skel(q.join()) == skel(pt.join());
    if (inName == 0) return joined ? .9 : 0; // must match the name itself, not only the town
    // a short name that is fully matched ranks above a long one ("Prime Turf" over "Prime Turf Arena Cafe")
    final extra = math.max(0, pt.length - q.length);
    final s = (sum / q.length) * (1 - math.min(.15, extra * .03));
    return joined ? math.max(s, .9) : s;
  }

  // ------------------------------------------------------------------ the list of areas
  static Future<bool> ensureManifest() async {
    if (!on) return false;
    if (_tiles == null) {
      final c = asMap(Store.ls('pfman'));
      if (c.isNotEmpty) _useManifest(asMap(c['m']), toI(c['t']));
    }
    final stale = nowMs() - _manT > 24 * 3600e3;
    if ((_tiles == null || stale) && Net.online) {
      _manJob ??= () async {
        try {
          final r = await Net.get('${base}manifest.json', ms: 20000);
          final m = asMap(jsonDecode(utf8.decode(r.bodyBytes)));
          if (m['t'] is List) {
            _useManifest(m, nowMs());
            Store.lsSet('pfman', {'t': _manT, 'm': m});
          }
        } catch (_) {}
        _manJob = null;
      }();
      if (_tiles == null) await _manJob;
    }
    return _tiles != null && _tiles!.isNotEmpty;
  }

  static void _useManifest(Map<String, dynamic> m, int t) {
    _man = {...m}..remove('t');
    _manT = t;
    _tiles = asList(m['t']).map((v) {
      final r = asList(v);
      return _Tile(toS(r[0]), toD(r[1]), toD(r[2]), toD(r[3]), toD(r[4]), toI(r[5]), toI(r[6]), toS(r[7]));
    }).toList();
    // drop saved areas that changed (a newer version is downloaded when needed)
    final keep = {for (final x in _tiles!) x.id: x.hash};
    _mem.removeWhere((id, _) => !keep.containsKey(id));
  }

  /// Is a point inside the region the files cover?
  static bool covers(double a, double o) {
    final r = asList(_man['region']);
    if (r.length < 4) return _tiles != null;
    return a >= toD(r[0]) && a <= toD(r[2]) && o >= toD(r[1]) && o <= toD(r[3]);
  }

  // ------------------------------------------------------------------ one area
  static Future<List<PFPlace>?> _tile(_Tile t, {bool pin = false}) {
    final m = _mem.remove(t.id);
    if (m != null) {
      _mem[t.id] = m; // most recently used
      _touch(t.id, pin);
      return Future.value(m);
    }
    return _loading[t.id] ??= () async {
      try {
        var txt = await PlaceDisk.read(t.id, t.hash);
        if (txt == null) {
          if (!Net.online) return null;
          final r = await http.get(Uri.parse('${base}t/${t.id}.json')).timeout(const Duration(seconds: 40));
          if (r.statusCode != 200) return null;
          txt = utf8.decode(r.bodyBytes);
          final sz = await PlaceDisk.write(t.id, t.hash, txt);
          _noteSize(t.id, sz);
        }
        final l = await compute(_parse, txt);
        _mem[t.id] = l;
        var total = _mem.values.fold<int>(0, (s, x) => s + x.length);
        while (total > _memMax && _mem.length > 1) {
          final k = _mem.keys.first;
          total -= _mem.remove(k)!.length;
        }
        _touch(t.id, pin);
        return l;
      } catch (_) {
        return null;
      } finally {
        _loading.remove(t.id);
      }
    }();
  }

  // ------------------------------------------------------------------ phone storage: keep under the limit
  static Map<String, dynamic> get _use => asMap(Store.ls('pfuse')); // id → [last used ms, bytes, pinned 1/0]
  static void _touch(String id, bool pin) {
    if (!PlaceDisk.persistent) return;
    final u = _use;
    final o = asList(u[id]);
    final pinned = o.length > 2 && o[2] == 1;
    // "last used" only needs to be roughly right: write it at most every 10 minutes per area
    if (o.isNotEmpty && (pinned || !pin) && nowMs() - toI(o[0]) < 600000) return;
    u[id] = [nowMs(), o.length > 1 ? o[1] : 0, pin || pinned ? 1 : 0];
    Store.lsSet('pfuse', u);
  }

  static void _noteSize(String id, int sz) {
    if (!PlaceDisk.persistent) return;
    final u = _use;
    final o = asList(u[id]);
    u[id] = [nowMs(), sz, o.length > 2 ? o[2] : 0];
    Store.lsSet('pfuse', u);
    _trim();
  }

  static Timer? _trimT;
  static void _trim() {
    _trimT?.cancel();
    _trimT = Timer(const Duration(seconds: 3), () async {
      final u = _use;
      final free = u.entries.where((e) => asList(e.value).length < 3 || asList(e.value)[2] != 1).toList()
        ..sort((x, y) => toI(asList(x.value)[0]).compareTo(toI(asList(y.value)[0])));
      var total = free.fold<int>(0, (s, e) => s + toI(asList(e.value).length > 1 ? asList(e.value)[1] : 0));
      final cap = capMb * 1000000;
      for (final e in free) {
        if (total <= cap) break;
        total -= toI(asList(e.value)[1]);
        await PlaceDisk.delete(e.key);
        u.remove(e.key);
      }
      Store.lsSet('pfuse', u);
    });
  }

  /// Space used on the phone (bytes): (all, kept for offline).
  static Future<(int, int)> used() async {
    final s = await PlaceDisk.sizes();
    final u = _use;
    var all = 0, pinned = 0;
    s.forEach((id, b) {
      all += b;
      final o = asList(u[id]);
      if (o.length > 2 && o[2] == 1) pinned += b;
    });
    return (all, pinned);
  }

  static Future<void> clear() async {
    await PlaceDisk.clear();
    Store.lsSet('pfuse', null);
    _mem.clear();
  }

  /// Download every area within [km] of a point (or the whole region) for offline search.
  /// [prog] gets (done, total). Returns the number of areas downloaded.
  static Future<int> download({double? lat, double? lng, double km = 100, void Function(int, int)? prog}) async {
    if (!await ensureManifest()) throw 'Offline place search is not set up yet.';
    final l = _tiles!.where((t) => lat == null || t.kmTo(lat, lng!) <= km).toList();
    var done = 0;
    for (var i = 0; i < l.length; i += 4) {
      await Future.wait(l.skip(i).take(4).map((t) async {
        await _tile(t, pin: true);
        _mem.remove(t.id); // keep memory free while downloading many
        done++;
        prog?.call(done, l.length);
      }));
    }
    _trim();
    return done;
  }

  /// Size of what [download] would fetch (bytes, as served — about a quarter of it once compressed).
  static int sizeAround(double? lat, double? lng, double km) =>
      (_tiles ?? const []).where((t) => lat == null || t.kmTo(lat, lng!) <= km).fold(0, (s, t) => s + t.bytes);

  // ------------------------------------------------------------------ by category: along a route / around a point
  static bool _isCat(PFPlace p, RegExp cat, RegExp? name) => cat.hasMatch(p.c) || (name != null && name.hasMatch(p.n));

  /// Places of a kind (e.g. petrol pumps) within [km] of a road, in the order you pass them.
  /// Returns (place, km along the road, km off the road).
  static Future<List<(PFPlace, double, double)>> alongRoute(List<LL> pts, double km, RegExp cat,
      {RegExp? name, int limit = 60}) async {
    if (!on || pts.length < 2 || !await ensureManifest()) return const [];
    // points every ~300 m along the road, with the distance travelled to each
    final sm = <(LL, double)>[(pts.first, 0)];
    var along = 0.0, since = 0.0;
    for (var i = 1; i < pts.length; i++) {
      final d = havLL(pts[i - 1], pts[i]);
      along += d;
      since += d;
      if (since >= .3 || i == pts.length - 1) {
        sm.add((pts[i], along));
        since = 0;
      }
    }
    // a grid of those points (~2 km cells) so each place is compared only with the road close to it
    const cell = .02;
    final grid = <String, List<int>>{};
    for (var i = 0; i < sm.length; i++) {
      grid.putIfAbsent('${(sm[i].$1.a / cell).floor()},${(sm[i].$1.o / cell).floor()}', () => []).add(i);
    }
    final tiles = _tiles!.where((t) {
      for (var i = 0; i < sm.length; i += 5) {
        if (t.kmTo(sm[i].$1.a, sm[i].$1.o) <= km + 1) return true;
      }
      return false;
    }).toList();
    if (tiles.length > 120) tiles.removeRange(120, tiles.length); // a very long road: the first part only
    final out = <(PFPlace, double, double)>[];
    final reach = (km / (cell * 111)).ceil() + 1;
    for (var k = 0; k < tiles.length; k += 4) {
      final lists = await Future.wait(tiles.skip(k).take(4).map((t) => _tile(t)));
      for (final l in lists) {
        if (l == null) continue;
        for (final p in l) {
          if (!_isCat(p, cat, name)) continue;
          final ca = (p.a / cell).floor(), co = (p.o / cell).floor();
          var best = double.infinity, at = 0.0;
          for (var x = -reach; x <= reach; x++) {
            for (var y = -reach; y <= reach; y++) {
              for (final i in grid['${ca + x},${co + y}'] ?? const <int>[]) {
                final d = hav(p.a, p.o, sm[i].$1.a, sm[i].$1.o);
                if (d < best) {
                  best = d;
                  at = sm[i].$2;
                }
              }
            }
          }
          if (best <= km) out.add((p, at, best));
        }
      }
    }
    // the same pump listed twice (e.g. two entrances): keep one
    final seen = <String>{};
    out.removeWhere((x) => !seen.add('${x.$1.n.toLowerCase()}|${(x.$1.a * 300).round()}|${(x.$1.o * 300).round()}'));
    out.sort((x, y) => x.$2.compareTo(y.$2));
    return out.take(limit).toList();
  }

  /// Places of a kind within [km] of a point, nearest first. Returns (place, km away).
  static Future<List<(PFPlace, double)>> nearBy(double lat, double lng, double km, RegExp cat,
      {RegExp? name, int limit = 20}) async {
    if (!on || !await ensureManifest() || !covers(lat, lng)) return const [];
    final tiles = _tiles!.where((t) => t.kmTo(lat, lng) <= km).toList();
    final lists = await Future.wait(tiles.take(16).map((t) => _tile(t)));
    final out = <(PFPlace, double)>[];
    for (final l in lists) {
      if (l == null) continue;
      for (final p in l) {
        if (!_isCat(p, cat, name)) continue;
        final d = hav(lat, lng, p.a, p.o);
        if (d <= km) out.add((p, d));
      }
    }
    out.sort((x, y) => x.$2.compareTo(y.$2));
    return out.take(limit).toList();
  }

  /// Size of the area files inside a box (bytes as served), for the region manager.
  static int sizeInBox(double s, double w, double n, double e) =>
      (_tiles ?? const []).where((t) => t.hits(s, w, n, e)).fold(0, (x, t) => x + t.bytes);

  /// Download every area file inside a box for offline search (kept until removed).
  static Future<int> downloadBox(double s, double w, double n, double e, {void Function(int, int)? prog}) async {
    if (!await ensureManifest()) throw 'Offline place search is not set up yet.';
    final l = _tiles!.where((t) => t.hits(s, w, n, e)).toList();
    var done = 0;
    for (var i = 0; i < l.length; i += 4) {
      await Future.wait(l.skip(i).take(4).map((t) async {
        await _tile(t, pin: true);
        _mem.remove(t.id);
        done++;
        prog?.call(done, l.length);
      }));
    }
    _trim();
    return done;
  }

  /// Remove the area files inside a box from the phone.
  static Future<void> removeBox(double s, double w, double n, double e) async {
    final u = _use;
    for (final t in (_tiles ?? const <_Tile>[]).where((t) => t.hits(s, w, n, e))) {
      await PlaceDisk.delete(t.id);
      u.remove(t.id);
      _mem.remove(t.id);
    }
    Store.lsSet('pfuse', u);
  }

  /// How much of a box is on the phone: (files kept, files in the box).
  static Future<(int, int)> boxState(double s, double w, double n, double e) async {
    final have = await PlaceDisk.sizes();
    final l = (_tiles ?? const <_Tile>[]).where((t) => t.hits(s, w, n, e)).toList();
    return (l.where((t) => have.containsKey(t.id)).length, l.length);
  }

  // ------------------------------------------------------------------ towns
  static Future<void> _loadTowns() async {
    if (_towns != null) return;
    try {
      final h = toS(_man['release']);
      var txt = await PlaceDisk.read('towns', h);
      if (txt == null) {
        if (!Net.online) return;
        final r = await http.get(Uri.parse('${base}towns.json')).timeout(const Duration(seconds: 40));
        if (r.statusCode != 200) return;
        txt = utf8.decode(r.bodyBytes);
        await PlaceDisk.write('towns', h, txt);
      }
      _towns = [
        for (final v in asList(asMap(jsonDecode(txt))['p'])) ...[
          (words(toS(asList(v)[0])), toS(asList(v)[0]), toD(asList(v)[1]) / 1e5, toD(asList(v)[2]) / 1e5, toI(asList(v)[3]) == 1),
          if (asList(v).length > 4)
            for (final al in toS(asList(v)[4]).split('|').where((x) => x.isNotEmpty))
              (words(al), toS(asList(v)[0]), toD(asList(v)[1]) / 1e5, toD(asList(v)[2]) / 1e5, toI(asList(v)[3]) == 1),
        ],
      ];
    } catch (_) {}
  }

  /// A town named in the query ("turf harur"): (its place, the query without it).
  static (PFPlace, List<String>)? _townIn(List<String> q, double a, double o) {
    final tw = _towns;
    if (tw == null || q.length < 2) return null;
    (PFPlace, List<String>)? best;
    var bestD = double.infinity;
    for (final t in tw) {
      if (t.$1.isEmpty || t.$1.length >= q.length) continue;
      // the town's words at the end (or start) of the query, spelling mistakes allowed
      for (final atEnd in [true, false]) {
        final part = atEnd ? q.sublist(q.length - t.$1.length) : q.sublist(0, t.$1.length);
        var ok = true;
        for (var i = 0; i < part.length; i++) {
          if (_wm(part[i], t.$1[i]) < .7) {
            ok = false;
            break;
          }
        }
        if (!ok) continue;
        final d = hav(a, o, t.$3, t.$4) + (t.$5 ? 30 : 0); // towns before districts of the same name
        if (d < bestD) {
          bestD = d;
          final rest = atEnd ? q.sublist(0, q.length - t.$1.length) : q.sublist(t.$1.length);
          best = (PFPlace(t.$2, 'town', t.$3, t.$4, ''), rest);
        }
      }
    }
    return best;
  }

  // ------------------------------------------------------------------ search
  /// Places matching [q] around (lat, lng), best first. Works offline for areas already on the phone.
  static Future<List<PFHit>> search(String q, double lat, double lng, {int limit = 8}) async {
    if (!on) return const [];
    var qw = words(q);
    if (qw.isEmpty || q.trim().length < 3) return const [];
    if (!await ensureManifest()) return const [];
    var ca = lat, co = lng;
    await _loadTowns();
    final tw = _townIn(qw, lat, lng);
    if (tw != null) {
      // "… harur": search around Harur, for the rest of the words
      ca = tw.$1.a;
      co = tw.$1.o;
      qw = tw.$2;
    }
    if (tw != null && qw.isEmpty) return [PFHit(tw.$1, 1, 1, hav(lat, lng, ca, co))]; // just the town
    if (!covers(ca, co)) return const [];
    final hits = <PFHit>[];
    for (final km in [35.0, 90.0]) {
      final tiles = _tiles!.where((t) => t.kmTo(ca, co) <= km).toList()..sort((x, y) => x.kmTo(ca, co).compareTo(y.kmTo(ca, co)));
      // at most ~250,000 places per search (busy city areas are small files, so the nearest come first)
      var n = 0;
      final use = <_Tile>[];
      for (final t in tiles) {
        if (n > _memMax && use.isNotEmpty) break;
        use.add(t);
        n += t.count;
      }
      final lists = await Future.wait(use.map((t) => _tile(t)));
      hits.clear();
      final seen = <String>{};
      for (final l in lists) {
        if (l == null) continue;
        for (final p in l) {
          final nm = nameMatch(qw, p);
          if (nm < .6) continue;
          final d = hav(ca, co, p.a, p.o);
          final key = '${p.n.toLowerCase()}|${(p.a * 500).round()}|${(p.o * 500).round()}';
          if (!seen.add(key)) continue;
          // the name decides first, then the distance
          final s = nm * nm * .75 + math.exp(-d / 25) * .25;
          hits.add(PFHit(p, s, nm, d));
        }
      }
      if (hits.where((h) => h.nameMatch >= .85).length >= 3) break; // enough good ones nearby
    }
    hits.sort((x, y) => y.score.compareTo(x.score));
    return hits.take(limit).toList();
  }
}
