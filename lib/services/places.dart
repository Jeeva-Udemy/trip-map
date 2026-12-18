import 'dart:async';

import '../core/models.dart';
import '../core/place_index.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'backend.dart';
import 'net.dart';

typedef Prog = void Function(Map<String, String> src, List<Place> list);

const srcNames = {
  'db': 'Our database',
  'cache': 'Saved results',
  'tt': 'TomTom',
  'wiki': 'Wikipedia',
  'osm': 'OpenStreetMap'
};

/// Finding tourist places: our database first, then OpenStreetMap, Wikipedia and TomTom together.
class Places {
  static bool partial = false;
  static bool lastFromDb = false;
  static const placeTtl = 3600000; // on-device copy: 1 hour online (always used offline)

  static String pkey(double lat, double lng, int r) => 'pl2:${lat.toStringAsFixed(2)},${lng.toStringAsFixed(2)}:$r';

  /// Grid of places for the duplicate checks (same name, or a few hundred metres apart).
  static GridIndex<Place> _index() => GridIndex<Place>(0.3, lat: (p) => p.a, lng: (p) => p.o, name: (p) => p.n);

  static List<Place> mergeDb(List<Place> db) {
    final a = [...db]..sort((x, y) => x.d.compareTo(y.d));
    final out = <Place>[];
    final ix = _index();
    for (final p in a) {
      final ln = p.n.toLowerCase();
      if (ix.near(p.a, p.o, 0.3).any((q) => q.n.toLowerCase() == ln)) continue;
      out.add(p);
      ix.add(p);
    }
    return out.take(80).toList();
  }

  static List<Place> mergeP(List<List<Place>?> lists) {
    final out = <Place>[];
    final ix = _index();
    for (final l in lists) {
      for (final p in l ?? const <Place>[]) {
        if (ix.named(p.n).isNotEmpty || ix.near(p.a, p.o, 0.15).isNotEmpty) continue;
        out.add(p);
        ix.add(p);
      }
    }
    out.sort((a, b) => a.d.compareTo(b.d));
    return out.take(40).toList();
  }

  static const _op = [
    'https://overpass-api.de/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
    'https://overpass.private.coffee/api/interpreter',
    'https://maps.mail.ru/osm/tools/overpass/api/interpreter',
  ];

  /// Ask all mirrors (staggered by 1.5 s); first good answer wins.
  static Future<Map<String, dynamic>> overpass(String q) {
    final body = 'data=${Uri.encodeComponent(q)}';
    final c = Completer<Map<String, dynamic>>();
    var fails = 0;
    for (var k = 0; k < _op.length; k++) {
      final u = _op[k];
      Future.delayed(Duration(milliseconds: k * 1500), () async {
        if (c.isCompleted) return;
        try {
          dynamic j;
          try {
            j = await Net.postForm(u, body, ms: 25000);
          } catch (_) {
            if (c.isCompleted) return;
            j = await Net.getJson('$u?$body', ms: 25000);
          }
          final m = asMap(j);
          if (m['elements'] == null) throw 'bad';
          if (!c.isCompleted) c.complete(m);
        } catch (_) {
          fails++;
          if (fails == _op.length && !c.isCompleted) c.completeError('overpass');
        }
      });
    }
    return c.future;
  }

  static Future<List<Place>?> osmPlaces(double lat, double lng, int r) async {
    const f = [
      '["tourism"~"attraction|viewpoint|museum|zoo|theme_park|gallery|aquarium"]',
      '["historic"~"monument|castle|fort|memorial|archaeological_site|ruins"]',
      '["natural"~"waterfall|peak|cave_entrance|beach"]',
      '["leisure"~"garden|nature_reserve|park"]["name"]',
      '["amenity"="place_of_worship"]["tourism"]',
    ];
    final q = '[out:json][timeout:25];(${f.map((x) => 'nwr$x(around:$r,$lat,$lng);').join()});out center 150;';
    try {
      final j = await overpass(q);
      final seen = <String>{};
      final out = <Place>[];
      for (final ev in asList(j['elements'])) {
        final e = asMap(ev), t = asMap(e['tags']);
        final n = toS(t['name:en']).isNotEmpty ? toS(t['name:en']) : toS(t['name']);
        final a = e['lat'] ?? asMap(e['center'])['lat'], o = e['lon'] ?? asMap(e['center'])['lon'];
        if (n.isEmpty || a == null || seen.contains(n)) continue;
        seen.add(n);
        final ty = [t['tourism'], t['historic'], t['natural'], t['leisure'], 'place'].map(toS).firstWhere((s) => s.isNotEmpty);
        out.add(Place(n: n, a: toD(a), o: toD(o), t: ty.replaceAll('_', ' '), d: hav(lat, lng, toD(a), toD(o)), src: 'osm'));
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  static const _wt = {'landmark', 'mountain', 'waterbody', 'forest', 'isle', 'pass', 'glacier'};
  static final _bad = RegExp(
      r'school|college|universit|hospital|station|airport|village|district|taluk|constituenc|panchayat|block|municipal|railway|\bward\b|census|bank|company|hotel|road|highway|police|court|post office',
      caseSensitive: false);

  static Future<List<Place>> wikiPlaces(double lat, double lng, int r) async {
    try {
      final j = asMap(await Net.getJson(
          'https://en.wikipedia.org/w/api.php?action=query&list=geosearch&gscoord=$lat%7C$lng&gsradius=${r < 10000 ? r : 10000}&gslimit=60&gsprop=type&format=json&origin=*',
          ms: 15000));
      return asList(asMap(j['query'])['geosearch'])
          .map(asMap)
          .where((g) => (g['type'] == null || _wt.contains(g['type'])) && !_bad.hasMatch(toS(g['title'])) && toD(g['dist']) > 300)
          .map((g) => Place(
              n: toS(g['title']).replaceAll(RegExp(r'\s*\(.*\)$'), ''),
              a: toD(g['lat']),
              o: toD(g['lon']),
              t: g['type'] != null && g['type'] != 'landmark' ? toS(g['type']) : 'attraction',
              d: hav(lat, lng, toD(g['lat']), toD(g['lon'])),
              src: 'wiki'))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// tourist attraction, museum, park & recreation area, beach
  static Future<List<Place>> ttPlaces(double lat, double lng, int r) async {
    if (!Net.ttOn()) return [];
    try {
      final j = asMap(await Net.getJson(
          '${Net.ttBase()}search/2/nearbySearch/.json?lat=$lat&lon=$lng&radius=$r&limit=100&categorySet=7376,7317,9362,9357&language=en-GB&${Net.ttQ()}',
          ms: 15000));
      return asList(j['results']).map(asMap).where((x) => asMap(x['poi'])['name'] != null && x['position'] != null).map((x) {
        final poi = asMap(x['poi']), pos = asMap(x['position']);
        final cl = asList(poi['classifications']);
        final c = cl.isNotEmpty
            ? toS(asMap(cl.first)['code'])
            : (asList(poi['categories']).isNotEmpty ? toS(asList(poi['categories']).first) : 'attraction');
        return Place(
            n: toS(poi['name']),
            a: toD(pos['lat']),
            o: toD(pos['lon']),
            t: c.toLowerCase().replaceAll('_', ' '),
            d: hav(lat, lng, toD(pos['lat']), toD(pos['lon'])),
            src: 'tt');
      }).toList();
    } catch (e) {
      Net.ttFail(e);
      return [];
    }
  }

  /// All live sources at once; the list grows as each answers. OpenStreetMap gets ~12 s more once the others are in.
  static Future<({List<Place> list, bool complete})> livePlaces(
      double lat, double lng, int r, Map<String, String> s, Prog prog, List<Place> seed) {
    final l = <String, List<Place>?>{'osm': null, 'tt': null, 'wiki': null};
    final t0 = DateTime.now().millisecondsSinceEpoch;
    final useTT = Net.ttOn();
    s['osm'] = 'wait';
    s['wiki'] = 'wait';
    if (useTT) s['tt'] = 'wait';
    prog(s, []);
    final c = Completer<({List<Place> list, bool complete})>();
    var pend = useTT ? 3 : 2;
    Timer? timer;
    List<Place> cur() => mergeP([seed, l['osm'], l['tt'], l['wiki']]);
    void end(bool complete) {
      if (c.isCompleted) return;
      timer?.cancel();
      final list = cur();
      if (list.isEmpty) {
        c.completeError('Could not load tourist places right now. Check your internet and try again.');
      } else {
        c.complete((list: list, complete: complete));
      }
    }

    void got(String k, List<Place>? v) {
      if (c.isCompleted) return;
      l[k] = v;
      s[k] = v != null ? 'ok' : 'no';
      pend--;
      prog(s, cur());
      if (pend == 0) {
        end(l['osm'] != null);
      } else if (pend == 1 && s['osm'] == 'wait' && cur().isNotEmpty) {
        timer?.cancel();
        final wait = 12000 - (DateTime.now().millisecondsSinceEpoch - t0);
        timer = Timer(Duration(milliseconds: wait < 2500 ? 2500 : wait), () {
          s['osm'] = 'no';
          prog(s, cur());
          end(false);
        });
      }
    }

    osmPlaces(lat, lng, r).then((v) => got('osm', v));
    wikiPlaces(lat, lng, r).then((v) => got('wiki', v));
    if (useTT) ttPlaces(lat, lng, r).then((v) => got('tt', v));
    return c.future;
  }

  static Future<List<Place>?> dbNear(double lat, double lng, int r, String q) async {
    if (!Backend.on || !Net.online) return null;
    try {
      final j = await Backend.getAction(
          'action=near&lat=${lat.toStringAsFixed(5)}&lng=${lng.toStringAsFixed(5)}&r=$r${q.isNotEmpty ? '&q=${Uri.encodeComponent(q)}' : ''}',
          ms: 10000);
      if (j['ok'] != true) return null;
      return asList(j['places']).map(asMap).map((p) => Place(
          n: toS(p['n']),
          a: toD(p['a']),
          o: toD(p['o']),
          t: toS(p['t']).isEmpty ? 'attraction' : toS(p['t']),
          d: hav(lat, lng, toD(p['a']), toD(p['o'])),
          src: 'db')).toList();
    } catch (_) {
      return null;
    }
  }

  /// Everything found outside our database is added to it, so the next search there is instant.
  static void pushPlaces(List<Place> list, bool signedIn) {
    if (!Backend.on || !signedIn) return;
    final l = list.where((p) => p.src.isNotEmpty && p.src != 'db').toList();
    if (l.isEmpty) return;
    Backend.api('addPlaces', {
      'list': l.map((p) => {'n': p.n, 'a': p.a, 'o': p.o, 't': p.t, 's': p.src}).toList()
    }).catchError((_) => <String, dynamic>{});
  }

  static Future<List<Place>> _fetchBase(double lat, double lng, int r, Prog prog,
      {bool live = false, String q = '', bool signedIn = false}) async {
    partial = false;
    lastFromDb = false;
    final key = pkey(lat, lng, r);
    final cv = live ? null : Store.get('r', key);
    final c = cv == null ? null : asMap(cv);
    final cl = asList(c?['list']);
    if (c != null && cl.isNotEmpty && nowMs() - toI(c['t']) < placeTtl) {
      lastFromDb = c['db'] == 1;
      final l = cl.map(Place.fromJson).toList();
      prog({'cache': 'ok'}, l);
      return l;
    }
    // Places come ONLY from our own database (Neon) — see neon/functions/api.ts "near".
    if (!Backend.on) {
      throw 'The place database is not connected in this build (BACKEND_URL is not set). Add the BACKEND_URL variable on GitHub and build again.';
    }
    final s = <String, String>{'db': 'wait'};
    prog(s, []);
    final db = await dbNear(lat, lng, r, q);
    if (db == null) {
      s['db'] = 'no';
      prog(s, []);
      if (cl.isNotEmpty) {
        partial = true; // offline / server not reachable: use the copy saved on the phone
        return cl.map(Place.fromJson).toList();
      }
      throw 'Could not reach our place database. Check your internet and try again.';
    }
    s['db'] = 'ok';
    final l = mergeDb(db);
    lastFromDb = true;
    prog(s, l);
    Store.put('r', key, {'t': nowMs(), 'list': l.map((p) => p.toJson()).toList(), 'db': 1});
    return l;

    // ---- Live sources: switched off. Searches use only our database. ----
    // Kept for reference (and still used by Admin → Database → "Add an area" to fill the database):
    //
    // if (s.containsKey('db')) s['db'] = 'no';
    // try {
    //   final res = await livePlaces(lat, lng, r, s, prog, db ?? []);   // OpenStreetMap + Wikipedia + TomTom
    //   pushPlaces(res.list, signedIn);
    //   if (res.complete) {
    //     Store.put('r', key, {'t': nowMs(), 'list': res.list.map((p) => p.toJson()).toList()});
    //   } else {
    //     partial = true;
    //   }
    //   return res.list;
    // } catch (e) {
    //   if (db != null && db.isNotEmpty) { partial = true; return mergeP([db]); }
    //   if (cl.isNotEmpty) { partial = true; return cl.map(Place.fromJson).toList(); }
    //   rethrow;
    // }
  }

  // ---- approved community places (cached; refreshed every 10 min when online) ----
  static List<Map<String, dynamic>> comm = asList(Store.ls('comm')).map(asMap).toList();
  static int commT = toI(Store.ls('commT'));

  static Future<List<Map<String, dynamic>>> community({bool force = false}) async {
    if (!Backend.on || !Net.online || (!force && nowMs() - commT < 600000)) return comm;
    try {
      // only downloaded again when it changed (ETag); otherwise the saved copy is still right
      final r = await Backend.getTagged('action=places', comm.isEmpty ? '' : toS(Store.ls('commE')), ms: 15000);
      if (r.j != null) {
        comm = asList(r.j!['places']).map(asMap).toList();
        Store.lsSet('comm', comm);
        Store.lsSet('commE', r.tag);
      }
      commT = nowMs();
      Store.lsSet('commT', commT);
    } catch (_) {}
    return comm;
  }

  static Future<List<Place>> withCommunity(List<Place> out, double lat, double lng, int r, List<dynamic> myPlaces) async {
    final cm = await community();
    final near = <Place>[];
    // the first place of [out] with the same name or within 150 m (found through a grid, not by checking all)
    final ix = _index(), pos = Map<Place, int>.identity();
    for (var i = 0; i < out.length; i++) {
      ix.add(out[i]);
      pos[out[i]] = i;
    }
    for (final c in cm) {
      final a = toD(c['lat']), o = toD(c['lng']), d = hav(lat, lng, a, o);
      if (!(d * 1000 <= r)) continue;
      Place? dup;
      for (final q in [...ix.named(toS(c['name'])), ...ix.near(a, o, 0.15)]) {
        if (dup == null || pos[q]! < pos[dup]!) dup = q;
      }
      final media = asList(c['media']).map(asMap).toList();
      if (dup != null) {
        dup.media = media;
        dup.desc = toS(c['description']);
        dup.cid = toS(c['id']);
        if (!dup.t.contains('★')) dup.t = '${dup.t} · ★ community';
        if (toS(c['fee']).isNotEmpty) dup.fee = toS(c['fee']);
        if (toS(c['season']).isNotEmpty || toS(c['tod']).isNotEmpty) {
          dup.season = toS(c['season']);
          dup.tod = toS(c['tod']);
          dup.tip = toS(c['tip']);
        }
      } else {
        near.add(Place(
            n: toS(c['name']),
            a: a,
            o: o,
            t: '${toS(c['category']).isEmpty ? 'place' : toS(c['category'])} · ★ community',
            d: d,
            media: media,
            desc: toS(c['description']),
            cid: toS(c['id']),
            fee: toS(c['fee']),
            own: c['ownership'] == 'private' ? 'private' : '',
            season: toS(c['season']),
            tod: toS(c['tod']),
            tip: toS(c['tip'])));
      }
    }
    for (final mv in myPlaces) {
      final m = asMap(mv);
      final a = toD(m['a']), o = toD(m['o']), d = hav(lat, lng, a, o);
      if (d * 1000 > r) continue;
      final x = Place(
          n: toS(m['n']),
          a: a,
          o: o,
          t: '${toS(m['t']).isEmpty ? 'place' : toS(m['t'])} · private',
          d: d,
          desc: toS(m['desc']),
          fee: toS(m['fee']),
          season: toS(m['season']),
          tod: toS(m['tod']),
          tip: toS(m['tip']),
          pid: toS(m['id']),
          pmedia: asList(m['media']).map(asMap).toList());
      final ln = x.n.toLowerCase();
      final dups = [...out, ...near].where((q) => q.n.toLowerCase() == ln && hav(q.a, q.o, a, o) < 0.15);
      if (dups.isNotEmpty) {
        final dup = dups.first;
        dup
          ..a = x.a
          ..o = x.o
          ..t = x.t
          ..d = x.d
          ..desc = x.desc
          ..fee = x.fee
          ..season = x.season
          ..tod = x.tod
          ..tip = x.tip
          ..pid = x.pid
          ..pmedia = x.pmedia;
      } else {
        near.add(x);
      }
    }
    final base = out.where((p) => p.cid.isEmpty || near.contains(p)).toList();
    final res = [...base.take(40 - near.length < 0 ? 0 : 40 - near.length), ...near];
    res.sort((a, b) => a.d.compareTo(b.d));
    return res;
  }

  /// Places around a point: saved copy (1 hour) → our database, plus community and private places.
  static Future<List<Place>> fetchPlaces(double lat, double lng, int r, Prog prog,
      {bool live = false, String q = '', bool signedIn = false, List<dynamic> myPlaces = const []}) async {
    try {
      final o = await _fetchBase(lat, lng, r, prog, live: live, q: q, signedIn: signedIn);
      return await withCommunity(o, lat, lng, r, myPlaces);
    } catch (e) {
      final c = await withCommunity([], lat, lng, r, myPlaces);
      if (c.isEmpty) rethrow;
      partial = true;
      return c;
    }
  }

  // ---- entry fees & best times approved by the admin ----
  static final Map<String, List<Map<String, dynamic>>> fees = {};
  static Future<List<Map<String, dynamic>>?> loadFees(double lat, double lng) async {
    if (!Backend.on || !Net.online) return null;
    final k = '${lat.toStringAsFixed(2)},${lng.toStringAsFixed(2)}';
    if (fees.containsKey(k)) return fees[k];
    try {
      final j = await Backend.getAction(
          'action=fees&lat=${lat.toStringAsFixed(5)}&lng=${lng.toStringAsFixed(5)}&r=60000',
          ms: 10000);
      if (j['ok'] == true) {
        fees[k] = asList(j['fees']).map(asMap).toList();
        return fees[k];
      }
    } catch (_) {}
    return null;
  }

  /// Returns true when something changed.
  static bool applyFees(List<Place> places, List<Map<String, dynamic>> f) {
    var ch = false;
    for (final p in places) {
      final m = f.where((x) {
        final d = hav(toD(x['a']), toD(x['o']), p.a, p.o);
        return (toS(x['n']).toLowerCase() == p.n.toLowerCase() && d < 1) || d < 0.08;
      });
      if (m.isEmpty) continue;
      final x = m.first;
      if (toS(x['f']).isNotEmpty && p.fee != toS(x['f'])) {
        p.fee = toS(x['f']);
        ch = true;
      }
      if ((toS(x['s']).isNotEmpty || toS(x['t']).isNotEmpty) &&
          (p.season != toS(x['s']) || p.tod != toS(x['t']) || p.tip != toS(x['p']))) {
        p.season = toS(x['s']);
        p.tod = toS(x['t']);
        p.tip = toS(x['p']);
        ch = true;
      }
    }
    return ch;
  }
}
