import 'dart:math' as math;

import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'net.dart';

/// Road routing: OSRM (free) with TomTom (live traffic) when a key is set.
/// Legs are cached on the device so saved trips still route offline.
class Routing {
  static const rh = {
    'moto': ['https://routing.openstreetmap.de/routed-car', 'https://router.project-osrm.org'],
    'car': ['https://routing.openstreetmap.de/routed-car', 'https://router.project-osrm.org'],
    'bike': ['https://routing.openstreetmap.de/routed-bike'],
    'foot': ['https://routing.openstreetmap.de/routed-foot'],
  };
  static const ttm = {'car': 'car', 'bike': 'bicycle', 'foot': 'pedestrian', 'moto': 'motorcycle'};

  static String stepTxt(Map t) {
    final m = asMap(t['maneuver']);
    final y = toS(m['type']), d = toS(m['modifier']), name = toS(t['name']);
    final n = name.isNotEmpty ? ' onto $name' : '';
    if (y == 'depart') return 'Start${name.isNotEmpty ? ' on $name' : ''}';
    if (y == 'arrive') return 'Arrive at your destination';
    if (y == 'roundabout' || y == 'rotary') return 'At the roundabout take exit ${toS(m['exit'])}$n';
    if (y == 'continue' || y == 'new name') return 'Continue${d.isNotEmpty && d != 'straight' ? ' $d' : ''}$n';
    if (y == 'fork') return 'Keep $d$n';
    return (d == 'straight' ? 'Go straight' : 'Turn $d') + n;
  }

  static String ttMod(String v) {
    if (v.contains('SHARP_LEFT')) return 'sharp left';
    if (v.contains('SHARP_RIGHT')) return 'sharp right';
    if (RegExp(r'(BEAR|KEEP)_LEFT').hasMatch(v)) return 'slight left';
    if (RegExp(r'(BEAR|KEEP)_RIGHT').hasMatch(v)) return 'slight right';
    if (v.contains('TURN_LEFT')) return 'left';
    if (v.contains('TURN_RIGHT')) return 'right';
    if (v.contains('UTURN')) return 'uturn';
    if (v.contains('STRAIGHT')) return 'straight';
    return '';
  }

  static Future<Map<String, dynamic>> _osrm(String m, List<LL> pts) async {
    final h = rh[m] ?? rh['car']!;
    final c = pts.map((p) => '${p.o.toStringAsFixed(6)},${p.a.toStringAsFixed(6)}').join(';');
    Object? last;
    for (final base in h) {
      try {
        final j = asMap(await Net.getJson('$base/route/v1/driving/$c?overview=false&geometries=geojson&steps=true',
            ms: 25000));
        final r = asList(j['routes']);
        if (r.isEmpty) throw 'none';
        return asMap(r.first);
      } catch (e) {
        last = e;
      }
    }
    throw last ?? 'none';
  }

  static Leg legObj(Map l) {
    final pts = <LL>[], steps = <RStep>[];
    for (final t in asList(l['steps'])) {
      final tm = asMap(t);
      final co = asList(asMap(tm['geometry'])['coordinates']);
      for (var j = 0; j < co.length; j++) {
        if (pts.isNotEmpty && j == 0) continue;
        final q = asList(co[j]);
        pts.add(LL(toD(q[1]), toD(q[0])));
      }
      final mv = asMap(tm['maneuver']);
      steps.add(RStep(stepTxt(tm), toD(tm['distance']), toS(mv['type']), toS(mv['modifier'])));
    }
    return Leg(pts, toD(l['distance']) / 1000, toD(l['duration']) / 60, steps);
  }

  static Future<List<Leg>> osrmLegs(String m, List<LL> p) async {
    final r = await _osrm(m, p);
    return asList(r['legs']).map((l) => legObj(asMap(l))).toList();
  }

  static List<RStep> _ttSteps(List ins, double a, double b, bool forLeg) {
    final I = ins.where((t) {
      final o = toD(asMap(t)['routeOffsetInMeters']);
      final arr = RegExp('ARRIVE|WAYPOINT').hasMatch(toS(asMap(t)['maneuver']));
      return forLeg ? (arr ? (o - b).abs() < 3 : (o >= a - 1 && o < b)) : true;
    }).map(asMap).toList();
    return [
      for (var k = 0; k < I.length; k++)
        () {
          final t = I[k];
          final mv = toS(t['maneuver']);
          final nx = k + 1 < I.length ? toD(I[k + 1]['routeOffsetInMeters']) : b;
          return RStep(
              toS(t['message']).isNotEmpty ? toS(t['message']) : mv.toLowerCase().replaceAll('_', ' '),
              math.max(0.0, nx - toD(t['routeOffsetInMeters'])),
              RegExp('ARRIVE|WAYPOINT').hasMatch(mv)
                  ? 'arrive'
                  : mv.contains('ROUNDABOUT')
                      ? 'roundabout'
                      : mv.contains('DEPART')
                          ? 'depart'
                          : 'turn',
              ttMod(mv));
        }()
    ];
  }

  /// One TomTom request for a whole tour (up to 150 stops).
  static Future<List<Leg>> ttRoute(String m, List<LL> pts) async {
    try {
      final loc = pts.map((p) => '${p.a.toStringAsFixed(6)},${p.o.toStringAsFixed(6)}').join(':');
      final j = asMap(await Net.getJson(
          '${Net.ttBase()}routing/1/calculateRoute/$loc/json?travelMode=${ttm[m]}&traffic=true&routeRepresentation=polyline&instructionsType=text&language=en-GB&${Net.ttQ()}',
          ms: 25000));
      final rs = asList(j['routes']);
      if (rs.isEmpty) throw 'bad';
      final r = asMap(rs.first);
      final legs = asList(r['legs']);
      if (legs.length != pts.length - 1) throw 'bad';
      final ins = asList(asMap(r['guidance'])['instructions']);
      double off = 0;
      return legs.map((lv) {
        final l = asMap(lv);
        final len = toD(asMap(l['summary'])['lengthInMeters']);
        final a = off, b = off + len;
        off = b;
        return Leg(
            asList(l['points']).map((q) => LL(toD(asMap(q)['latitude']), toD(asMap(q)['longitude']))).toList(),
            len / 1000,
            toD(asMap(l['summary'])['travelTimeInSeconds']) / 60,
            _ttSteps(ins, a, b, true),
            src: 'tomtom');
      }).toList();
    } catch (e) {
      Net.ttFail(e);
      rethrow;
    }
  }

  static Future<List<Leg>> legsFor(String m, List<LL> p) async {
    if (Net.ttOn()) {
      try {
        return await ttRoute(m, p);
      } catch (_) {}
    }
    return osrmLegs(m, p);
  }

  static final Map<String, Leg> _lc = {};
  static String lk(String m, LL a, LL b) =>
      '$m:${a.a.toStringAsFixed(5)},${a.o.toStringAsFixed(5)}>${b.a.toStringAsFixed(5)},${b.o.toStringAsFixed(5)}';
  static Leg? legGet(String k) {
    if (_lc.containsKey(k)) return _lc[k];
    final v = Store.get('r', k);
    if (v == null) return null;
    final l = Leg.fromJson(v);
    _lc[k] = l;
    return l;
  }

  static void legPut(String k, Leg v) {
    _lc[k] = v;
    Store.put('r', k, v.toJson());
  }

  /// Road legs between consecutive points; null entries where no route could be found.
  static Future<List<Leg?>> routeLegs(String m, List<LL> pts, {bool nocache = false}) async {
    final ks = [for (var i = 0; i < pts.length - 1; i++) lk(m, pts[i], pts[i + 1])];
    final L = nocache ? List<Leg?>.filled(ks.length, null) : ks.map(legGet).toList();
    if (L.every((x) => x != null) || !Net.online) return L;
    final ch = Net.ttOn() ? 150 : 25;
    final jobs = <Future>[];
    for (var s = 0; s < pts.length - 1; s += ch - 1) {
      final cp = pts.sublist(s, math.min(pts.length, s + ch));
      final start = s;
      if (L.sublist(start, start + cp.length - 1).every((x) => x != null)) continue;
      jobs.add(legsFor(m, cp).then((A) {
        for (var j = 0; j < A.length; j++) {
          if (nocache) {
            _lc[ks[start + j]] = A[j];
          } else {
            legPut(ks[start + j], A[j]);
          }
          L[start + j] = A[j];
        }
      }).catchError((_) {}));
    }
    await Future.wait(jobs);
    return L;
  }

  static Future<Leg> legRoute(LL a, LL b, String m) async {
    final L = await routeLegs(m, [a, b]);
    if (L.first == null) throw 'none';
    return L.first!;
  }

  static String _viaOf(List ins, double total) {
    final d = <String, double>{};
    for (var k = 0; k < ins.length; k++) {
      final t = asMap(ins[k]);
      final rn = asList(t['roadNumbers']);
      final r = rn.isNotEmpty ? toS(rn.first) : toS(t['street']);
      if (r.isEmpty) continue;
      final nx = k + 1 < ins.length ? toD(asMap(ins[k + 1])['routeOffsetInMeters']) : total;
      d[r] = (d[r] ?? 0.0) + math.max(0.0, nx - toD(t['routeOffsetInMeters']));
    }
    final ks = d.keys.toList()..sort((a, b) => d[b]!.compareTo(d[a]!));
    return ks.take(2).join(', ');
  }

  static Future<List<RouteAlt>> ttAlts(Pt a, Pt b, String tm, List<Pt> via) async {
    try {
      final loc = [a, ...via, b].map((q) => '${q.lat.toStringAsFixed(6)},${q.lng.toStringAsFixed(6)}').join(':');
      final j = asMap(await Net.getJson(
          '${Net.ttBase()}routing/1/calculateRoute/$loc/json?travelMode=$tm&traffic=true&maxAlternatives=${via.isNotEmpty ? 0 : 2}&computeTravelTimeFor=all&sectionType=traffic&routeRepresentation=polyline&instructionsType=text&language=en-GB&${Net.ttQ()}',
          ms: 25000));
      final R = asList(j['routes']).map((rv) {
        final r = asMap(rv);
        final pts = <LL>[];
        for (final l in asList(r['legs'])) {
          for (final q in asList(asMap(l)['points'])) {
            pts.add(LL(toD(asMap(q)['latitude']), toD(asMap(q)['longitude'])));
          }
        }
        final sm = asMap(r['summary']);
        final ins = asList(asMap(r['guidance'])['instructions']);
        final len = toD(sm['lengthInMeters']);
        return RouteAlt(pts, len / 1000, toD(sm['travelTimeInSeconds']) / 60, _ttSteps(ins, 0, len, false),
            legs: asList(r['legs']).map((l) {
              final q = asMap(asMap(l)['summary']);
              return KmMin(toD(q['lengthInMeters']) / 1000, toD(q['travelTimeInSeconds']) / 60);
            }).toList(),
            delay: toD(sm['trafficDelayInSeconds']) / 60,
            free: toD(sm['noTrafficTravelTimeInSeconds'] ?? sm['travelTimeInSeconds']) / 60,
            via: _viaOf(ins, len),
            src: 'tomtom',
            traffic: asList(r['sections'])
                .map(asMap)
                .where((x) => x['sectionType'] == 'TRAFFIC')
                .map((x) => Tr(toI(x['startPointIndex']), toI(x['endPointIndex']), toI(x['magnitudeOfDelay'])))
                .toList());
      }).where((r) => r.pts.length > 1).toList();
      if (R.isEmpty) throw 'none';
      return R;
    } catch (e) {
      Net.ttFail(e);
      rethrow;
    }
  }

  static RouteAlt joinLegs(List<Leg> ls) {
    final pts = <LL>[], steps = <RStep>[];
    double km = 0, mn = 0;
    for (var i = 0; i < ls.length; i++) {
      final l = ls[i];
      pts.addAll(i > 0 && l.pts.isNotEmpty ? l.pts.sublist(1) : l.pts);
      km += l.km;
      mn += l.min;
      steps.addAll(l.steps);
    }
    return RouteAlt(pts, km, mn, steps, legs: ls.map((l) => KmMin(l.km, l.min)).toList());
  }

  static Future<List<RouteAlt>> osrmAlts(Pt a, Pt b, List<Pt> via) async {
    final c = [a, ...via, b].map((q) => '${q.lng.toStringAsFixed(6)},${q.lat.toStringAsFixed(6)}').join(';');
    Object? last;
    for (final base in rh['car']!) {
      try {
        final j = asMap(await Net.getJson(
            '$base/route/v1/driving/$c?alternatives=${via.isNotEmpty ? 'false' : '3'}&overview=false&geometries=geojson&steps=true',
            ms: 25000));
        final rs = asList(j['routes']);
        if (rs.isEmpty) throw 'none';
        return rs.map((rv) {
          final r = asMap(rv);
          final o = joinLegs(asList(r['legs']).map((l) => legObj(asMap(l))).toList());
          o.via = asList(r['legs']).map((l) => toS(asMap(l)['summary'])).where((s) => s.isNotEmpty).join(', ');
          o.src = 'osrm';
          return o;
        }).toList();
      } catch (e) {
        last = e;
      }
    }
    throw last ?? 'none';
  }

  /// start → destination (through its stops): up to 3 routes, fastest first.
  static Future<List<RouteAlt>> altRoutes(Pt a, Pt b, List<Pt> stops, {String tm = 'car'}) async {
    final via = stops.where((q) => isFin(q.lat) && isFin(q.lng)).toList();
    try {
      List<RouteAlt> L;
      if (Net.ttOn()) {
        try {
          L = await ttAlts(a, b, tm, via);
        } catch (_) {
          L = await osrmAlts(a, b, via);
        }
      } else {
        L = await osrmAlts(a, b, via);
      }
      L.sort((x, y) => x.min.compareTo(y.min));
      return L;
    } catch (_) {
      final P = [a, ...via, b].map((q) => q.ll).toList();
      final L = await routeLegs('car', P, nocache: true);
      if (L.isEmpty || L.any((x) => x == null)) throw 'none';
      final o = L.length > 1 ? joinLegs(L.cast<Leg>()) : RouteAlt(L[0]!.pts, L[0]!.km, L[0]!.min, L[0]!.steps);
      return [o];
    }
  }

  /// Road distances from one point to many (OSRM table): [[metres, seconds], ...]
  static Future<List<List<double?>>> table(LL src, List<LL> P) async {
    final c = [src, ...P].map((p) => '${p.o.toStringAsFixed(6)},${p.a.toStringAsFixed(6)}').join(';');
    Object? last;
    for (final base in rh['car']!) {
      try {
        final j = asMap(await Net.getJson('$base/table/v1/driving/$c?sources=0&annotations=distance,duration',
            ms: 20000));
        final ds = asList(j['distances']);
        if (ds.isEmpty) throw 'none';
        final row = asList(ds[0]);
        final du = asList(j['durations']).isNotEmpty ? asList(asList(j['durations'])[0]) : const [];
        return [
          for (var i = 0; i < P.length; i++)
            [row[i + 1] == null ? null : toD(row[i + 1]), du.length > i + 1 && du[i + 1] != null ? toD(du[i + 1]) : null]
        ];
      } catch (e) {
        last = e;
      }
    }
    throw last ?? 'none';
  }
}
