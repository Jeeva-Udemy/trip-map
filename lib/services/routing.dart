import 'dart:convert';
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

  // ---------------- route options: avoid tolls / highways / ferries ----------------
  /// What to avoid on car and motorbike routes: any of 'toll', 'motorway', 'ferry' (kept on the phone).
  static Set<String> avoid() => asList(Store.ls('avoid')).map(toS).where(const {'toll', 'motorway', 'ferry'}.contains).toSet();
  static void setAvoid(Set<String> v) => Store.lsSet('avoid', v.isEmpty ? null : (v.toList()..sort()));
  static String avoidSig() => (avoid().toList()..sort()).join(',');

  /// OSRM's public car profile can leave out one kind of road at a time (toll, motorway or ferry).
  static String _osrmExclude(String m) {
    if (m != 'car' && m != 'moto') return '';
    final a = avoid();
    return a.length == 1 ? '&exclude=${a.first}' : '';
  }

  /// More than one thing to avoid: OSRM can't, so only TomTom / Valhalla routes are used.
  static bool get _osrmCantAvoid => avoid().length > 1;

  static String _ttAvoid(String tm) {
    if (tm != 'car' && tm != 'motorcycle') return '';
    const k = {'toll': 'tollRoads', 'motorway': 'motorways', 'ferry': 'ferries'};
    return avoid().map((x) => '&avoid=${k[x]}').join();
  }

  /// Speed limit from an OSRM maxspeed annotation: {speed: 50, unit: "km/h"} / {unknown: true} / {none: true}.
  static int _maxspeed(dynamic v) {
    final m = asMap(v);
    final sp = toD(m['speed']);
    if (sp <= 0) return 0;
    return toS(m['unit']).contains('mph') ? (sp * 1.609).round() : sp.round();
  }

  /// GET an OSRM url with speed-limit annotations; servers that don't know them are asked again without.
  static Future<Map<String, dynamic>> _osrmGet(String url) async {
    try {
      return asMap(await Net.getJson('$url&annotations=maxspeed', ms: 25000));
    } on HttpErr catch (e) {
      if (e.code != 400 || e.why.contains('xclude')) rethrow;
      return asMap(await Net.getJson(url, ms: 25000));
    }
  }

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
        final j = await _osrmGet('$base/route/v1/driving/$c?overview=false&geometries=geojson&steps=true${_osrmExclude(m)}');
        final r = asList(j['routes']);
        if (r.isEmpty) throw 'none';
        return asMap(r.first);
      } catch (e) {
        last = e;
      }
    }
    throw last ?? 'none';
  }

  // ---------------- flyover / service road / lanes (like Google Maps) ----------------
  static final _svcRe = RegExp(r'service\s*(road|lane)|frontage|slip\s*road', caseSensitive: false);
  static final _flyRe = RegExp(r'fly\s*-?over|bridge|overpass|over\s*bridge|\bROB\b|elevated|viaduct|skyway', caseSensitive: false);

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  static const _generic = {'road', 'rd', 'street', 'st', 'main', 'salai', 'highway', 'nagar', 'lane', 'the', 'new', 'old'};
  static Set<String> _toks(String s) =>
      s.split(RegExp(r'[;\s,/-]+')).map(_norm).where((t) => t.length > 1 && !_generic.contains(t)).toSet();

  /// What kind of road a turn puts you on. [prev] = road before the turn, [road] = road after it
  /// (names and numbers, e.g. "NH44 Salem Main Road").
  static String roadHint(String type, String prev, String road, {bool bridge = false}) {
    if (_svcRe.hasMatch(road)) return 'service';
    if (bridge || _flyRe.hasMatch(road)) return 'flyover';
    final fork = type == 'fork' || type.contains('ramp') || type == 'exit';
    if (!fork) return '';
    final pr = _toks(prev), rd = _toks(road);
    // the same road number / name goes on after the fork: you stay on the main road (usually the flyover)
    if (pr.isNotEmpty && rd.isNotEmpty && pr.intersection(rd).isNotEmpty) return 'main';
    // leaving the main road onto an unnamed road / exit: the service road
    if (type == 'off ramp' || type == 'exit' || road.trim().isEmpty) return 'service';
    return '';
  }

  /// OSRM lanes of the intersection where the turn is made.
  static String _lanes(Map step) {
    final ints = asList(step['intersections']);
    if (ints.isEmpty) return '';
    final ln = asList(asMap(ints.first)['lanes']);
    if (ln.length < 2) return '';
    return ln.map((x) {
      final m = asMap(x);
      final ind = asList(m['indications']).map(toS).where((s) => s.isNotEmpty).join('+');
      return '${ind.isEmpty ? 'straight' : ind}${m['valid'] == true ? '*' : ''}';
    }).join('|');
  }

  static Leg legObj(Map l) {
    final pts = <LL>[], steps = <RStep>[];
    var prevRoad = '';
    for (final t in asList(l['steps'])) {
      final tm = asMap(t);
      final co = asList(asMap(tm['geometry'])['coordinates']);
      for (var j = 0; j < co.length; j++) {
        if (pts.isNotEmpty && j == 0) continue;
        final q = asList(co[j]);
        pts.add(LL(toD(q[1]), toD(q[0])));
      }
      final mv = asMap(tm['maneuver']);
      final ty = toS(mv['type']), road = '${toS(tm['ref'])} ${toS(tm['name'])}'.trim();
      steps.add(RStep(stepTxt(tm), toD(tm['distance']), ty, toS(mv['modifier']),
          h: roadHint(ty, prevRoad, road), ln: _lanes(tm)));
      prevRoad = road;
    }
    final leg = Leg(pts, toD(l['distance']) / 1000, toD(l['duration']) / 60, steps);
    // one maxspeed per road segment, in the same order as the points of the line
    final ms = asList(asMap(l['annotation'])['maxspeed']);
    if (ms.isNotEmpty) leg.sl = Leg.slFrom(ms.map(_maxspeed).toList());
    return leg;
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
          String rd(Map x) => '${asList(x['roadNumbers']).map(toS).join(' ')} ${toS(x['street'])}'.trim();
          final tty = mv.contains('EXIT') || mv.contains('MOTORWAY') ? 'exit' : (mv.contains('KEEP') || mv.contains('BEAR') ? 'fork' : 'turn');
          final hint = roadHint(tty, k > 0 ? rd(I[k - 1]) : '', rd(t));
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
              ttMod(mv),
              h: hint);
        }()
    ];
  }

  /// One TomTom request for a whole tour (up to 150 stops).
  static Future<List<Leg>> ttRoute(String m, List<LL> pts) async {
    try {
      final loc = pts.map((p) => '${p.a.toStringAsFixed(6)},${p.o.toStringAsFixed(6)}').join(':');
      final j = asMap(await Net.getJson(
          '${Net.ttBase()}routing/1/calculateRoute/$loc/json?travelMode=${ttm[m]}&traffic=true&routeRepresentation=polyline&instructionsType=text&language=en-GB${_ttAvoid(ttm[m] ?? '')}&${Net.ttQ()}',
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
        final ls = await ttRoute(m, p);
        // a few at a time: the free OSM router is shared
        for (var i = 0; i < ls.length; i += 3) {
          await Future.wait(ls.sublist(i, math.min(i + 3, ls.length)).map((l) => snapOsm(l, m: m)));
        }
        return ls;
      } catch (_) {}
    }
    return osrmLegs(m, p);
  }

  // ---------------- TomTom's line put on the map's roads ----------------
  /// TomTom picks the route (live traffic), but its road line comes from TomTom's own road data, which differs
  /// from the OpenStreetMap roads drawn on the map: the line ran beside the road or straight across blocks.
  /// The same route is traced again on OpenStreetMap roads (OSRM, through points along TomTom's line, each with
  /// the direction you travel there so it keeps to the right carriageway of a divided road) and that line is
  /// used — only when it really is the same route (same length within 5%, never more than ~250 m apart).
  /// Times, traffic, speed limits and directions stay TomTom's. On any problem TomTom's line is kept.
  static Future<void> snapOsm(Leg r, {String m = 'car'}) async {
    if (r.src != 'tomtom' || r.pts.length < 3 || !Net.online) return;
    try {
      final old = r.pts;
      final oc = _cumM(old);
      final total = oc.last;
      if (total < 300) return;
      // a point every ~800 m (at most ~70), with the direction of travel there
      final sp = math.max(800.0, total / 70);
      final idx = <int>[0];
      var next = sp;
      for (var i = 1; i < old.length - 1; i++) {
        if (oc[i] >= next && total - oc[i] > sp * .4) {
          idx.add(i);
          next = oc[i] + sp;
        }
      }
      idx.add(old.length - 1);
      String brg(int i) {
        final a = old[i == old.length - 1 ? i - 1 : i], b = old[i == old.length - 1 ? i : i + 1];
        return '${bearing(a, b).round() % 360},60';
      }

      final coords = idx.map((i) => '${old[i].o.toStringAsFixed(6)},${old[i].a.toStringAsFixed(6)}').join(';');
      final bearings = idx.map(brg).join(';');
      final radii = [for (var k = 0; k < idx.length; k++) k == 0 || k == idx.length - 1 ? '80' : '45'].join(';');
      final hosts = rh[m] ?? rh['car']!;
      List<LL>? got;
      for (final base in hosts) {
        try {
          final j = asMap(await Net.getJson(
              '$base/route/v1/driving/$coords?overview=full&geometries=polyline6&steps=false&continue_straight=true'
              '&bearings=$bearings&radiuses=$radii${_osrmExclude(m)}',
              ms: 9000));
          final rs = asList(j['routes']);
          if (rs.isEmpty) continue;
          got = _poly6(toS(asMap(rs.first)['geometry']));
          break;
        } catch (_) {}
      }
      if (got == null || got.length < 2) return;
      final nw = got;
      final nc = _cumM(nw);
      final nl = nc.last;
      if ((nl - total).abs() > total * .05 + 150) return; // a different way round
      // the same route all along: compare points at the same share of the way
      var far = 0;
      for (var f = 0.0; f <= 1.0001; f += .02) {
        if (havLL(_atFrac(old, oc, f), _atFrac(nw, nc, f)) * 1000 > 250) far++;
      }
      if (far > 2) return;
      // indexes into the old line (speed limits, traffic) → the same place on the new line
      int map(int i) {
        if (i <= 0) return 0;
        if (i >= old.length - 1) return nw.length - 1;
        final want = oc[i] / total * nl;
        var lo = 0, hi = nc.length - 1;
        while (lo < hi) {
          final mid = (lo + hi) >> 1;
          if (nc[mid] < want) {
            lo = mid + 1;
          } else {
            hi = mid;
          }
        }
        return lo;
      }

      r.sl = [for (final x in r.sl) [map(x[0]), x[1]]];
      if (r is RouteAlt) {
        r.traffic = [for (final t in r.traffic) Tr(map(t.i0), math.max(map(t.i0), map(t.i1)), t.m)];
      }
      r.pts = nw;
      r.cum = null; // measured again for navigation
      r.len = 0;
    } catch (_) {}
  }

  /// Metres along a line at each point.
  static List<double> _cumM(List<LL> p) {
    final c = List<double>.filled(p.length, 0);
    for (var i = 1; i < p.length; i++) {
      c[i] = c[i - 1] + havLL(p[i - 1], p[i]) * 1000;
    }
    return c;
  }

  /// The point [f] of the way along a line (0 = start, 1 = end).
  static LL _atFrac(List<LL> p, List<double> c, double f) {
    final s = c.last * f.clamp(0.0, 1.0);
    for (var i = 1; i < p.length; i++) {
      if (c[i] >= s) {
        final seg = c[i] - c[i - 1];
        final t = seg > 0 ? (s - c[i - 1]) / seg : 0.0;
        return LL(p[i - 1].a + (p[i].a - p[i - 1].a) * t, p[i - 1].o + (p[i].o - p[i - 1].o) * t);
      }
    }
    return p.last;
  }

  static final Map<String, Leg> _lc = {};
  static String lk(String m, LL a, LL b) {
    final av = (m == 'car' || m == 'moto') ? avoidSig() : '';
    return '$m${av.isNotEmpty ? '!$av' : ''}:${a.a.toStringAsFixed(5)},${a.o.toStringAsFixed(5)}>${b.a.toStringAsFixed(5)},${b.o.toStringAsFixed(5)}';
  }
  /// A saved road leg: older than a week it is fetched again when online (a road may have been built, opened or
  /// closed since); offline the saved one is used, however old.
  static Leg? legGet(String k) {
    if (_lc.containsKey(k)) return _lc[k];
    final v = Store.getRoad(k, online: Net.online);
    if (v == null) return null;
    final l = Leg.fromJson(v);
    _lc[k] = l;
    return l;
  }

  static void legPut(String k, Leg v) {
    _lc[k] = v;
    Store.putRoad(k, v.toJson());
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
      final base =
          '${Net.ttBase()}routing/1/calculateRoute/$loc/json?travelMode=$tm&traffic=true&maxAlternatives=${via.isNotEmpty ? 0 : 2}&computeTravelTimeFor=all&sectionType=traffic&routeRepresentation=polyline&instructionsType=text&language=en-GB${_ttAvoid(tm)}&${Net.ttQ()}';
      Map<String, dynamic> j;
      try {
        // speed limits along the road come as sections too
        j = asMap(await Net.getJson('$base&sectionType=speedLimit', ms: 25000));
      } on HttpErr catch (e) {
        if (e.code != 400) rethrow;
        j = asMap(await Net.getJson(base, ms: 25000));
      }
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
        final secs = asList(r['sections']).map(asMap).toList();
        final lim = List<int>.filled(math.max(0, pts.length - 1), 0);
        for (final x in secs.where((x) => toS(x['sectionType']) == 'SPEED_LIMIT')) {
          final v = toI(x['maxSpeedLimitInKmh']);
          for (var i = math.max(0, toI(x['startPointIndex'])); i < math.min(lim.length, toI(x['endPointIndex'])); i++) {
            lim[i] = v;
          }
        }
        return RouteAlt(pts, len / 1000, toD(sm['travelTimeInSeconds']) / 60, _ttSteps(ins, 0, len, false),
            legs: asList(r['legs']).map((l) {
              final q = asMap(asMap(l)['summary']);
              return KmMin(toD(q['lengthInMeters']) / 1000, toD(q['travelTimeInSeconds']) / 60);
            }).toList(),
            delay: toD(sm['trafficDelayInSeconds']) / 60,
            free: toD(sm['noTrafficTravelTimeInSeconds'] ?? sm['travelTimeInSeconds']) / 60,
            via: _viaOf(ins, len),
            major: _majorTt(ins, len),
            src: 'tomtom',
            traffic: secs
                .where((x) => x['sectionType'] == 'TRAFFIC')
                .map((x) => Tr(toI(x['startPointIndex']), toI(x['endPointIndex']), toI(x['magnitudeOfDelay'])))
                .toList())
          ..sl = Leg.slFrom(lim);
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
    final sl = <List<int>>[];
    double km = 0, mn = 0;
    for (var i = 0; i < ls.length; i++) {
      final l = ls[i];
      // this leg's points start at [off] in the joined line (the shared first point is dropped)
      final off = i > 0 && l.pts.isNotEmpty ? pts.length - 1 : pts.length;
      // the limit of the leg before doesn't run on into this one
      if (sl.isNotEmpty && sl.last[1] != 0 && (l.sl.isEmpty || l.sl.first[0] > 0)) sl.add([off, 0]);
      for (final x in l.sl) {
        final at = math.max(0, off + x[0]);
        if (sl.isNotEmpty && sl.last[0] >= at) sl.removeLast();
        if (sl.isEmpty || sl.last[1] != x[1]) sl.add([at, x[1]]);
      }
      pts.addAll(i > 0 && l.pts.isNotEmpty ? l.pts.sublist(1) : l.pts);
      km += l.km;
      mn += l.min;
      steps.addAll(l.steps);
    }
    return RouteAlt(pts, km, mn, steps, legs: ls.map((l) => KmMin(l.km, l.min)).toList())..sl = sl;
  }

  static Future<List<RouteAlt>> osrmAlts(Pt a, Pt b, List<Pt> via) async {
    final c = [a, ...via, b].map((q) => '${q.lng.toStringAsFixed(6)},${q.lat.toStringAsFixed(6)}').join(';');
    Object? last;
    for (final base in rh['car']!) {
      try {
        final j = await _osrmGet(
            '$base/route/v1/driving/$c?alternatives=${via.isNotEmpty ? 'false' : '3'}&overview=false&geometries=geojson&steps=true${_osrmExclude('car')}');
        final rs = asList(j['routes']);
        if (rs.isEmpty) throw 'none';
        return rs.map((rv) {
          final r = asMap(rv);
          final o = joinLegs(asList(r['legs']).map((l) => legObj(asMap(l))).toList());
          o.via = asList(r['legs']).map((l) => toS(asMap(l)['summary'])).where((s) => s.isNotEmpty).join(', ');
          o.src = 'osrm';
          o.major = _majorOsrm(r);
          return o;
        }).toList();
      } catch (e) {
        last = e;
      }
    }
    throw last ?? 'none';
  }

  // ---------------- road quality ----------------
  /// National / state / Asian highways, expressways and bypasses count as "main roads".
  static final _majorRe = RegExp(
      r'\b(NH|SH|AH|MDR|NE)\s*-?\s*\d|national\s+highway|state\s+highway|expressway|bypass|\bhighway\b',
      caseSensitive: false);
  static bool isMajor(String s) => _majorRe.hasMatch(s);

  static double _majorOsrm(Map r) {
    double tot = 0, maj = 0;
    for (final l in asList(r['legs'])) {
      for (final sv in asList(asMap(l)['steps'])) {
        final m = asMap(sv);
        final d = toD(m['distance']);
        tot += d;
        final motorway = asList(m['intersections']).any((i) => asList(asMap(i)['classes']).map(toS).contains('motorway'));
        if (motorway || isMajor('${toS(m['ref'])} ${toS(m['name'])}')) maj += d;
      }
    }
    return tot > 0 ? (maj / tot).clamp(0.0, 1.0).toDouble() : -1;
  }

  static double _majorTt(List ins, double total) {
    if (total <= 0 || ins.isEmpty) return -1;
    double maj = 0;
    for (var k = 0; k < ins.length; k++) {
      final t = asMap(ins[k]);
      final nx = k + 1 < ins.length ? toD(asMap(ins[k + 1])['routeOffsetInMeters']) : total;
      final seg = math.max(0.0, nx - toD(t['routeOffsetInMeters']));
      if (isMajor('${asList(t['roadNumbers']).map(toS).join(' ')} ${toS(t['street'])}')) maj += seg;
    }
    return (maj / total).clamp(0.0, 1.0).toDouble();
  }

  /// How good a route is to drive on: travel time, made longer for every stretch off the main roads
  /// (village roads are narrow / broken even when a router calls them fast). Lower is better.
  static double roadScore(RouteAlt r) {
    final m = r.major < 0 ? .5 : r.major;
    return r.min * (1 + .45 * (1 - m));
  }

  // ---------------- which route comes first: Fastest (default) · Shortest · Main roads ----------------
  /// 'fast': least time · 'short': least distance · 'main': highways / main roads (up to 35% + 10 min slower).
  static String pref() {
    final v = Store.ls('rpref')?.toString();
    return v == 'short' || v == 'main' ? v! : 'fast';
  }

  static void setPref(String v) => Store.lsSet('rpref', v == 'short' || v == 'main' ? v : null);

  /// The routes in the order of the chosen preference (best first).
  static List<RouteAlt> rank(List<RouteAlt> L, [String? by]) {
    if (L.length < 2) return L;
    switch (by ?? pref()) {
      case 'short':
        return [...L]..sort((x, y) => x.km.compareTo(y.km));
      case 'main':
        return rankMain(L);
      default:
        return [...L]..sort((x, y) => x.min.compareTo(y.min));
    }
  }

  /// At most [n] routes in [rank] order, but never without the fastest and the shortest one: a much shorter road
  /// is always offered, even when it is not first.
  static List<RouteAlt> pickTop(List<RouteAlt> L, {int n = 3, String? by}) {
    final r = rank(L, by);
    final out = r.take(n).toList();
    if (r.length <= n) return out;
    for (final must in [r[fastestIdx(r)], r[shortestIdx(r)]]) {
      if (out.any((x) => identical(x, must))) continue;
      // replace the last one that is neither the first, the fastest nor the shortest
      for (var i = out.length - 1; i > 0; i--) {
        if (identical(out[i], r[fastestIdx(r)]) || identical(out[i], r[shortestIdx(r)])) continue;
        out[i] = must;
        break;
      }
    }
    return out;
  }

  /// Best road to travel first, then the others fastest first. The best road is never one that is
  /// much slower than the fastest (35% + 10 min at most).
  static List<RouteAlt> rankMain(List<RouteAlt> L) {
    if (L.length < 2) return L;
    final fast = L.map((r) => r.min).reduce(math.min);
    final ok = L.where((r) => r.min <= fast * 1.35 + 10).toList()
      ..sort((x, y) => roadScore(x).compareTo(roadScore(y)));
    final best = ok.first;
    final rest = L.where((r) => !identical(r, best)).toList()..sort((x, y) => x.min.compareTo(y.min));
    return [best, ...rest];
  }

  /// Index of the fastest route in a list.
  static int fastestIdx(List<RouteAlt> l) {
    var bi = 0;
    for (var i = 1; i < l.length; i++) {
      if (l[i].min < l[bi].min) bi = i;
    }
    return bi;
  }

  /// Index of the shortest route (km) in a list.
  static int shortestIdx(List<RouteAlt> l) {
    var bi = 0;
    for (var i = 1; i < l.length; i++) {
      if (l[i].km < l[bi].km) bi = i;
    }
    return bi;
  }

  /// The routes were ranked by road quality (best first). Old saved trips were not.
  static bool ranked(List<RouteAlt> l) => l.length > 1 && l.every((r) => r.major >= 0);

  /// Two routes that are really the same road.
  static bool _same(RouteAlt a, RouteAlt b) {
    if (a.pts.length < 2 || b.pts.length < 2) return false;
    if ((a.km - b.km).abs() > math.max(1.0, a.km * .06)) return false;
    final st = math.max(1, a.pts.length ~/ 400);
    var far = 0;
    for (var f = .05; f < .96; f += .05) {
      final q = b.pts[((b.pts.length - 1) * f).floor()];
      var dmin = 1e9;
      for (var i = 0; i < a.pts.length; i += st) {
        final d = havLL(a.pts[i], q);
        if (d < dmin) dmin = d;
      }
      if (dmin > .35) far++;
    }
    return far <= 1;
  }

  // ---------------- Valhalla (FOSSGIS, free) ----------------
  // A second free router. It snaps to the closest road (small village roads and lanes included) and may use
  // minor / track roads, so it finds the short local roads people really use when OSRM only knows the long way round.
  static const vh = 'https://valhalla1.openstreetmap.de';

  static List<LL> _poly6(String s) {
    final out = <LL>[];
    var i = 0, lat = 0, lng = 0;
    while (i < s.length) {
      for (var k = 0; k < 2; k++) {
        var sh = 0, res = 0, b = 0;
        do {
          b = s.codeUnitAt(i++) - 63;
          res |= (b & 0x1f) << sh;
          sh += 5;
        } while (b >= 0x20 && i < s.length);
        final d = (res & 1) != 0 ? ~(res >> 1) : (res >> 1);
        if (k == 0) {
          lat += d;
        } else {
          lng += d;
        }
      }
      out.add(LL(lat / 1e6, lng / 1e6));
    }
    return out;
  }

  static String _vhType(int t) {
    if (t >= 1 && t <= 3) return 'depart';
    if (t >= 4 && t <= 6) return 'arrive';
    if (t == 26 || t == 27) return 'roundabout';
    if (t == 7 || t == 8 || t == 22 || t == 17) return 'continue';
    return 'turn';
  }

  static String _vhMod(int t) => const {
        2: 'right', 3: 'left', 5: 'right', 6: 'left', 8: 'straight', 9: 'slight right', 10: 'right',
        11: 'sharp right', 12: 'uturn', 13: 'uturn', 14: 'sharp left', 15: 'left', 16: 'slight left',
        17: 'straight', 18: 'slight right', 19: 'slight left', 20: 'slight right', 21: 'slight left',
        22: 'straight', 23: 'slight right', 24: 'slight left'
      }[t] ??
      '';

  static RouteAlt _vhTrip(Map t) {
    final legs = <Leg>[];
    final names = <String, double>{};
    double tot = 0, maj = 0;
    for (final lv in asList(t['legs'])) {
      final l = asMap(lv);
      final steps = <RStep>[];
      var prevRoad = '';
      for (final mv in asList(l['maneuvers'])) {
        final m = asMap(mv);
        final d = toD(m['length']) * 1000;
        final sn = asList(m['street_names']).map(toS).toList();
        tot += d;
        if (isMajor(sn.join(' '))) maj += d;
        if (sn.isNotEmpty) names[sn.first] = (names[sn.first] ?? 0) + d;
        final ty = toI(m['type']);
        // Valhalla: 18–21 = ramps / exits, 23–24 = keep right / left at a fork
        final vty = (ty >= 18 && ty <= 21) ? 'exit' : ((ty == 23 || ty == 24) ? 'fork' : _vhType(ty));
        final road = sn.join(' ');
        steps.add(RStep(toS(m['instruction']), d, _vhType(ty), _vhMod(ty), h: roadHint(vty, prevRoad, road)));
        prevRoad = road;
      }
      final sm = asMap(l['summary']);
      legs.add(Leg(_poly6(toS(l['shape'])), toD(sm['length']), toD(sm['time']) / 60, steps));
    }
    final o = joinLegs(legs);
    final ks = names.keys.toList()..sort((a, b) => names[b]!.compareTo(names[a]!));
    o
      ..via = ks.take(2).join(', ')
      ..src = 'valhalla'
      ..major = tot > 0 ? (maj / tot).clamp(0.0, 1.0).toDouble() : -1;
    return o;
  }

  /// [short]: mostly by distance (use_distance .9), to find a much shorter road the fastest-route search skips.
  static Future<List<RouteAlt>> valhallaAlts(Pt a, Pt b, List<Pt> via, {String tm = 'car', bool short = false}) async {
    final costing = tm == 'motorcycle' ? 'motorcycle' : 'auto';
    final body = {
      'locations': [
        for (final q in [a, ...via, b]) {'lat': q.lat, 'lon': q.lng}
      ],
      'costing': costing,
      'costing_options': {
        costing: {
          'use_tracks': .3,
          'use_living_streets': .5,
          if (short) 'use_distance': .9,
          if (avoid().contains('toll')) 'use_tolls': 0,
          if (avoid().contains('motorway')) 'use_highways': 0,
          if (avoid().contains('ferry')) 'use_ferry': 0,
        }
      },
      if (via.isEmpty && !short) 'alternates': 2,
      'directions_options': {'units': 'kilometers', 'language': 'en-US'},
    };
    final j = asMap(await Net.getJson('$vh/route?json=${Uri.encodeComponent(jsonEncode(body))}', ms: 25000));
    final trips = [
      asMap(j['trip']),
      for (final x in asList(j['alternates'])) asMap(asMap(x)['trip']),
    ];
    final R = trips.where((t) => asList(t['legs']).isNotEmpty).map(_vhTrip).where((r) => r.pts.length > 1).toList();
    if (R.isEmpty) throw 'none';
    return R;
  }

  /// start → destination (through its stops): up to 3 routes, the best road to travel first.
  /// Routes come from TomTom (live traffic) or OSRM, plus Valhalla for local roads OSRM misses.
  static Future<List<RouteAlt>> altRoutes(Pt a, Pt b, List<Pt> stops, {String tm = 'car'}) async {
    final via = stops.where((q) => isFin(q.lat) && isFin(q.lng)).toList();
    try {
      Future<List<RouteAlt>> prim() async {
        if (Net.ttOn()) {
          try {
            final r = await ttAlts(a, b, tm, via);
            // put TomTom's lines on the map's roads (all at once: a second or so)
            await Future.wait(r.map((x) => snapOsm(x, m: tm == 'motorcycle' ? 'moto' : 'car')));
            return r;
          } catch (_) {}
        }
        if (_osrmCantAvoid) return <RouteAlt>[]; // OSRM can't leave out two kinds of road: Valhalla does it
        return osrmAlts(a, b, via);
      }

      final road = tm == 'car' || tm == 'motorcycle';
      final res = await Future.wait([
        prim().catchError((_) => <RouteAlt>[]),
        road ? valhallaAlts(a, b, via, tm: tm).catchError((_) => <RouteAlt>[]) : Future.value(<RouteAlt>[]),
        // the shortest road too: the fastest-route search can skip a much shorter road (that is what made some
        // trips take the long way round)
        road ? valhallaAlts(a, b, via, tm: tm, short: true).catchError((_) => <RouteAlt>[]) : Future.value(<RouteAlt>[]),
      ]);
      final L = <RouteAlt>[...res[0]];
      for (final v in [...res[1], ...res[2]]) {
        if (!L.any((x) => _same(x, v))) L.add(v);
      }
      if (L.isEmpty) throw 'none';
      return pickTop(L);
    } catch (_) {
      final P = [a, ...via, b].map((q) => q.ll).toList();
      final L = await routeLegs('car', P, nocache: true);
      if (L.isEmpty || L.any((x) => x == null)) throw 'none';
      final o = L.length > 1 ? joinLegs(L.cast<Leg>()) : RouteAlt(L[0]!.pts, L[0]!.km, L[0]!.min, L[0]!.steps);
      return [o];
    }
  }

  /// Road km between every pair of points (OSRM table): m[i][j] = km from P[i] to P[j], null = no road.
  static Future<List<List<double?>>> matrix(List<LL> P) async {
    final c = P.map((p) => '${p.o.toStringAsFixed(6)},${p.a.toStringAsFixed(6)}').join(';');
    Object? last;
    for (final base in rh['car']!) {
      try {
        final j = asMap(await Net.getJson('$base/table/v1/driving/$c?annotations=distance', ms: 25000));
        final ds = asList(j['distances']);
        if (ds.length != P.length) throw 'none';
        return [
          for (final r in ds) [for (final v in asList(r)) v == null ? null : toD(v) / 1000]
        ];
      } catch (e) {
        last = e;
      }
    }
    throw last ?? 'none';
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
