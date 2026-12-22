import 'dart:async';

import '../core/models.dart';
import '../core/static_data.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'backend.dart';
import 'geocode.dart';
import 'map_places.dart';
import 'net.dart';
import 'picks.dart';
import 'place_files.dart';
import 'places.dart';

/// One suggestion in the search-as-you-type list.
class AcE {
  String n, sub, k, q;
  double a, o;
  List<String> nn; // normalised names
  List<String> w; // words
  AcE(this.n, List<String> alts, this.sub, this.a, this.o, this.k, [this.q = ''])
      : nn = [n, ...alts].map(acNorm).toList(),
        w = [] {
    w = nn.join(' ').split(' ');
  }
}

class AcItem {
  final AcE e;
  final int s;
  AcItem(this.e, this.s);
}

const acIcons = {'rec': '🕘', 'sea': '⭐', 'gz': '📍', 'st': '🗺️', 'reg': '🗺️', 'db': '🏞️', 'web': '🔎', 'pf': '📌', 'pick': '👍', 'mp': '🏪'};
const _ack = {'rec': 14, 'sea': 8, 'gz': 6, 'st': 2, 'reg': 3, 'db': 4, 'web': 0, 'pf': 0, 'pick': 0, 'mp': 0};

/// Instant, typo-tolerant suggestions (popular towns, your trips, our database) + live results.
class AC {
  static List<AcE>? _list;
  static final Map<String, List<AcE>> _remote = {};
  static List<dynamic>? db = asMap(Store.ls('nm1'))['v'] is List ? asList(asMap(Store.ls('nm1'))['v']) : null;

  /// Provided by the app state: the user's trips.
  static Iterable<Trip> Function() trips = () => const [];

  static void invalidate() => _list = null;

  static void _build() {
    final l = <AcE>[];
    final seen = <String, List<AcE>>{};
    void add(AcE e) {
      final s = seen.putIfAbsent(e.nn.first, () => []);
      final m = s.where((x) => !isFin(x.a) || !isFin(e.a) || hav(x.a, x.o, e.a, e.o) < 30);
      if (m.isNotEmpty) {
        final x = m.first;
        for (final n in e.nn) {
          if (!x.nn.contains(n)) {
            x.nn.add(n);
            x.w = x.nn.join(' ').split(' ');
          }
        }
        if (x.q.isEmpty && e.q.isNotEmpty) x.q = e.q;
        if (!isFin(x.a) && isFin(e.a)) {
          x.a = e.a;
          x.o = e.o;
        }
        return;
      }
      s.add(e);
      l.add(e);
    }

    for (final r in asList(Store.ls('acr')).map(asMap)) {
      add(AcE(toS(r['n']), [], toS(r['sub']).isEmpty ? 'Recent search' : toS(r['sub']), toD(r['a'], double.nan),
          toD(r['o'], double.nan), 'rec'));
    }
    for (final t in trips()) {
      if (t.deleted || t.kind.isNotEmpty) continue;
      add(AcE(t.name, [if (t.q.isNotEmpty) t.q], t.label.isNotEmpty && t.label != t.name ? t.label : 'Your trip', t.lat,
          t.lng, 'rec'));
    }
    Geo.gc.forEach((k, v) {
      final r = asMap(v);
      if (r['lat'] == null) return;
      final parts = k.split('|');
      add(AcE(toS(r['name']), [if (parts.length > 1) parts[1]],
          toS(r['label']).isNotEmpty && r['label'] != r['name'] ? toS(r['label']) : 'Searched before', toD(r['lat']),
          toD(r['lng']), 'rec'));
    });
    for (final d in kDESTS) {
      add(AcE(d.n, [], '${d.st} · ${d.ty}', d.a, d.o, 'sea'));
    }
    for (final g in kGZS.split('|')) {
      final i = g.indexOf(':');
      final st = kSTN[g.substring(0, i)] ?? '';
      for (final x in g.substring(i + 1).split(';')) {
        final p = x.split('/');
        add(AcE(p[0], p.sublist(1), st, double.nan, double.nan, 'gz', '${p[0]}, $st'));
      }
    }
    for (final v in kSTN.values) {
      add(AcE(v, [], 'State · India', double.nan, double.nan, 'st', '$v, India'));
    }
    for (final rv in db ?? const []) {
      final r = asList(rv);
      if (r.length < 3) continue;
      final kind = r.length > 5 && toI(r[5]) == 1;
      final sub = kind
          ? (r.length > 4 && toS(r[4]).isNotEmpty ? '${toS(r[4])} · district' : 'District')
          : [if (r.length > 3) toS(r[3]), if (r.length > 4) toS(r[4])].where((s) => s.isNotEmpty).join(', ');
      add(AcE(toS(r[0]), [], sub.isEmpty ? 'Tour Guide place' : sub, toD(r[1], double.nan), toD(r[2], double.nan),
          kind ? 'reg' : 'db'));
    }
    for (final c in Places.comm) {
      add(AcE(toS(c['name']), [], 'Community place', toD(c['lat'], double.nan), toD(c['lng'], double.nan), 'db'));
    }
    _list = l;
  }

  static int score(AcE e, String q) {
    var best = 0;
    final ql = q.length, tol = ql < 4 ? 0 : (ql < 5 ? 1 : 2);
    for (var i = 0; i < e.nn.length; i++) {
      final n = e.nn[i];
      if (n == q) return 120 - i;
      if (n.startsWith(q)) {
        final v = 100 - (n.length - ql > 20 ? 20 : n.length - ql) - i;
        if (v > best) best = v;
      }
    }
    if (best > 0) return best;
    for (final w in e.w) {
      if (w.startsWith(q)) best = 85;
    }
    if (best > 0) return best;
    if (ql >= 3) {
      for (final n in e.nn) {
        if (n.indexOf(q) > 0) best = 70;
      }
    }
    if (best > 0 || tol == 0) return best;
    final c = [...e.nn, ...e.w.where((w) => w.length >= 4)];
    for (final w in c) {
      for (var l = ql - 1 < 1 ? 1 : ql - 1; l <= ql + 2; l++) {
        if (l > w.length) break;
        final d = osa(q, w.substring(0, l), tol);
        if (d <= tol) {
          final v = (l == w.length ? 60 : 56) - d * 8 + (w[0] == q[0] ? 6 : 0);
          if (v > best) best = v;
        }
      }
    }
    return best;
  }

  static List<AcItem> local(String q, Pt? me) {
    if (_list == null) _build();
    final qq = acNorm(q);
    if (qq.isEmpty) return [];
    final out = <AcItem>[];
    for (final e in _list!) {
      var sc = score(e, qq);
      if (sc == 0) continue;
      sc += _ack[e.k] ?? 0;
      if (me != null && isFin(e.a)) {
        final km = hav(me.lat, me.lng, e.a, e.o);
        sc += km < 50 ? 6 : (km < 300 ? 3 : 0);
      }
      out.add(AcItem(e, sc));
    }
    out.sort((x, y) => y.s != x.s ? y.s.compareTo(x.s) : x.e.n.length.compareTo(y.e.n.length));
    return out.take(7).toList();
  }

  static List<AcItem> recent() {
    if (_list == null) _build();
    return _list!.where((e) => e.k == 'rec').take(5).map((e) => AcItem(e, 0)).toList();
  }

  static void remember(String n, double a, double o, String sub) {
    if (n.isEmpty || !isFin(a)) return;
    final l = asList(Store.ls('acr')).map(asMap).where((r) => toS(r['n']).toLowerCase() != n.toLowerCase()).toList();
    l.insert(0, {'n': n, 'a': a, 'o': o, 'sub': sub});
    Store.lsSet('acr', l.take(8).toList());
    _list = null;
  }

  static List<AcE>? cachedRemote(String q) {
    final k = acNorm(q);
    if (_remote.containsKey(k)) return _remote[k];
    for (var l = k.length - 1; l >= 3; l--) {
      final c = _remote[k.substring(0, l)];
      if (c != null) return c.where((e) => score(e, k) > 0).toList();
    }
    return null;
  }

  /// Suggestions from outside the phone's lists: places other people picked for these words (👍),
  /// the offline place files (📍, also without internet), then the online services (🔎).
  static Future<List<AcE>> fetch(String q, Pt? b) async {
    final k = acNorm(q);
    if (_remote.containsKey(k)) return _remote[k]!;
    final pkF = Picks.find(q, b);
    final mpF = MapPlaces.byName(q, b); // shops / buildings added in the app
    final pfF = b != null
        ? PlaceFiles.search(q, b.lat, b.lng, limit: 6).catchError((_) => <PFHit>[])
        : Future.value(<PFHit>[]);
    var web = <AcE>[];
    if (Net.online) {
      try {
        web = await _web(q, b);
      } catch (_) {}
    }
    final pk = await pkF, pf = await pfF, mp = await mpF;
    String cat(String c) => c.isEmpty || c == 'town' ? '' : c.replaceAll('_', ' ');
    final top = <AcE>[
      for (final p in pk) AcE(p.$1, [], p.$2.isNotEmpty ? p.$2 : 'Picked by others', p.$3, p.$4, 'pick'),
      for (final p in mp) AcE(p.n, [], p.sub.isNotEmpty ? p.sub : 'Added in the app', p.a, p.o, 'mp'),
      for (final h in pf)
        AcE(h.p.n, [], [h.p.ar, cat(h.p.c)].where((s) => s.isNotEmpty && s.toLowerCase() != h.p.n.toLowerCase()).join(' · '),
            h.p.a, h.p.o, 'pf'),
    ];
    final out = <AcE>[];
    for (final e in [...top, ...web]) {
      // the same place from two sources: keep the first
      if (out.any((x) => hav(x.a, x.o, e.a, e.o) < .25 && x.nn.first == e.nn.first)) continue;
      out.add(e);
    }
    final l = out.take(8).toList();
    if (Net.online) _remote[k] = l; // offline lists may be missing the online results: don't keep them
    return l;
  }

  static Future<List<AcE>> _web(String q, Pt? b) async {
    final cc = Geo.userCC();
    List<AcE>? l;
    if (Net.ttOn()) {
      try {
        final j = asMap(await Net.getJson(
            '${Net.ttBase()}search/2/search/${Uri.encodeComponent(q)}.json?typeahead=true&limit=6&idxSet=Geo,POI&language=en-GB${cc.isNotEmpty ? '&countrySet=$cc' : ''}${b != null ? '&lat=${b.lat.toStringAsFixed(3)}&lon=${b.lng.toStringAsFixed(3)}' : ''}&${Net.ttQ()}',
            ms: 6000));
        l = asList(j['results']).map(asMap).map((r) {
          final a = asMap(r['address']), geo = r['type'] == 'Geography', pos = asMap(r['position']);
          final n = geo
              ? [a['municipality'], a['countrySecondarySubdivision'], a['countrySubdivision'], a['freeformAddress']]
                  .map(toS)
                  .firstWhere((s) => s.isNotEmpty, orElse: () => q)
              : [asMap(r['poi'])['name'], a['freeformAddress']].map(toS).firstWhere((s) => s.isNotEmpty, orElse: () => q);
          return AcE(n, [], [geo ? '' : toS(a['municipality']), toS(a['countrySubdivision'])].where((s) => s.isNotEmpty).join(', '),
              toD(pos['lat']), toD(pos['lon']), 'web');
        }).toList();
      } catch (e) {
        Net.ttFail(e);
      }
    }
    // Esri places near you (shops, colleges, grounds…): better coverage in India than OpenStreetMap
    List<AcE> es = [];
    if (l == null) {
      try {
        es = (await Geo.esriAc(q, b, cc)).map((c) => AcE(c.$1, [], c.$2, c.$3, c.$4, 'web')).toList();
      } catch (_) {}
    }
    if (l == null) {
      final j = asMap(await Net.getJson(
          'https://photon.komoot.io/api/?limit=7&lang=en&q=${Uri.encodeComponent(q)}${b != null ? '&lat=${b.lat.toStringAsFixed(3)}&lon=${b.lng.toStringAsFixed(3)}' : ''}',
          ms: 6000));
      l = asList(j['features']).map(asMap).where((f) {
        final c2 = toS(asMap(f['properties'])['countrycode']).toUpperCase();
        return cc.isEmpty || c2.isEmpty || c2 == cc;
      }).map((f) {
        final pr = asMap(f['properties']);
        final co = asList(asMap(f['geometry'])['coordinates']);
        return AcE(
            toS(pr['name']).isNotEmpty ? toS(pr['name']) : q,
            [],
            [pr['city'] != pr['name'] ? toS(pr['city']) : '', toS(pr['county']), toS(pr['state'])]
                .where((s) => s.isNotEmpty)
                .take(2)
                .join(', '),
            toD(co[1]),
            toD(co[0]),
            'web');
      }).toList();
      // Esri first, then OpenStreetMap results that aren't the same place
      l = [
        ...es,
        ...l.where((p) => !es.any((e) => hav(e.a, e.o, p.a, p.o) < .3)),
      ].take(8).toList();
    }
    return l;
  }

  static List<AcItem> merge(List<AcItem> loc, List<AcE> web) {
    final out = [...loc];
    for (final e in web) {
      if (out.length >= 8) break;
      if (out.any((x) => x.e.nn.first == e.nn.first && (!isFin(x.e.a) || hav(x.e.a, x.e.o, e.a, e.o) < 15))) continue;
      out.add(AcItem(e, 0));
    }
    return out;
  }

  /// Remember the exact place picked from the list so the search finds that one.
  static void use(AcE e) {
    final key = e.n.toLowerCase().trim();
    if (isFin(e.a)) {
      Geo.fg[key] = GeoResult(e.n, e.a, e.o, e.sub.isNotEmpty && e.k != 'rec' ? '${e.n}, ${e.sub.split(' · ').first}' : e.n);
    } else if (e.q.isNotEmpty) {
      Geo.gzq[key] = e.q;
    }
  }

  /// A typo typed and Go pressed without picking: the confident best match ("yercad" -> Yercaud).
  static AcE? fix(String q, Pt? me) {
    final lk = q.toLowerCase().trim();
    if (q.isEmpty || Geo.fg.containsKey(lk) || Geo.gzq.containsKey(lk)) return null;
    final l = local(q, me);
    if (l.isEmpty) return null;
    final t = l.first;
    final qq = acNorm(q);
    if (t.e.nn.contains(qq)) {
      if (t.e.q.isNotEmpty) Geo.gzq[lk] = t.e.q;
      return null;
    }
    if (t.e.nn.any((n) => n.startsWith(qq))) return null;
    final typo = t.e.nn.any((n) => osa(qq, n, 2) <= (qq.length < 5 ? 1 : 2));
    return typo ? t.e : null;
  }

  /// The place-database names: cached on the phone, refreshed twice a day.
  static void refreshNames() {
    final c = asMap(Store.ls('nm1'));
    if (c.isNotEmpty && nowMs() - toI(c['t']) < 43200000) return;
    Timer(const Duration(milliseconds: 2500), () async {
      if (!Backend.on || !Net.online) return;
      try {
        // the 8000 names are downloaded only when they changed (ETag); otherwise the saved list is kept
        final r = await Backend.getTagged('action=names', c.isEmpty ? '' : toS(c['e']), ms: 20000);
        final j = r.j;
        if (j == null) {
          Store.lsSet('nm1', {...c, 't': nowMs()});
        } else if (j['ok'] == true) {
          db = asList(j['names']);
          Store.lsSet('nm1', {'t': nowMs(), 'v': db, 'e': r.tag});
          _list = null;
        }
      } catch (_) {}
    });
  }
}
