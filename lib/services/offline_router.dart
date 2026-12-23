import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../core/util.dart';
import 'net.dart';
import 'place_disk.dart';

/// Re-routing with no signal (ghats, forests): the roads in a corridor around the planned route are
/// downloaded once (OpenStreetMap, through Overpass) and kept on the phone as a small road graph.
/// When you leave the route offline, the new way is worked out on the phone (A* on that graph).
class OfflineRouter extends ChangeNotifier {
  static final i = OfflineRouter._();
  OfflineRouter._();

  static const _op = [
    'https://overpass-api.de/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
    'https://overpass.private.coffee/api/interpreter',
  ];

  /// km/h used for each kind of road (a little below the limits: Indian roads are slow).
  static const _speed = {
    'motorway': 80, 'trunk': 65, 'primary': 55, 'secondary': 45, 'tertiary': 38, 'unclassified': 30,
    'residential': 22, 'living_street': 12, 'motorway_link': 40, 'trunk_link': 40, 'primary_link': 35,
    'secondary_link': 30, 'tertiary_link': 28, 'road': 25,
  };
  static const _classes = [
    'motorway', 'trunk', 'primary', 'secondary', 'tertiary', 'unclassified', 'residential', 'living_street',
    'motorway_link', 'trunk_link', 'primary_link', 'secondary_link', 'tertiary_link', 'road',
  ];

  _Graph? _g;
  String sig = '';
  bool busy = false;
  String status = '';

  /// A road graph for the current route is on the phone.
  bool get ready => _g != null && _g!.lat.isNotEmpty;

  static String sigOf(List<LL> route) {
    if (route.length < 2) return '';
    final a = route.first, b = route.last;
    return 'rg_${a.a.toStringAsFixed(3)}_${a.o.toStringAsFixed(3)}_${b.a.toStringAsFixed(3)}_${b.o.toStringAsFixed(3)}_${route.length}';
  }

  /// Loads the saved graph for [route] (when there is one). Returns true when ready.
  Future<bool> load(List<LL> route) async {
    final s = sigOf(route);
    if (s.isEmpty) return false;
    if (s == sig && ready) return true;
    final txt = await PlaceDisk.read(s, 'v1');
    if (txt == null) return false;
    try {
      _g = await compute(_Graph.fromText, txt);
      sig = s;
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Downloads the roads within ~1.2 km of [route] (in pieces of ~60 km) and keeps them for offline re-routing.
  Future<bool> prepare(List<LL> route, {void Function(String)? prog}) async {
    final s = sigOf(route);
    if (s.isEmpty || busy) return false;
    if (await load(route)) return true;
    if (!Net.online) return false;
    busy = true;
    status = 'Saving roads for offline re-routing…';
    notifyListeners();
    try {
      // the route thinned to a point every ~700 m, cut into pieces
      final thin = <LL>[route.first];
      var acc = 0.0;
      for (var i = 1; i < route.length; i++) {
        acc += havLL(route[i - 1], route[i]);
        if (acc >= .7 || i == route.length - 1) {
          thin.add(route[i]);
          acc = 0;
        }
      }
      const per = 85; // points per Overpass request (~60 km)
      final parts = <String>[];
      for (var k = 0; k < thin.length - 1; k += per - 1) {
        final seg = thin.sublist(k, math.min(thin.length, k + per));
        final ll = seg.map((p) => '${p.a.toStringAsFixed(5)},${p.o.toStringAsFixed(5)}').join(',');
        final q = '[out:json][timeout:120];way(around:1200,$ll)["highway"~"^(${_classes.join('|')})\$"]->.w;'
            '.w out body qt;node(w.w);out skel qt;';
        prog?.call('Saving roads for offline re-routing… part ${parts.length + 1} of ${((thin.length - 1) / (per - 1)).ceil()}');
        parts.add(await _ask(q));
        if (parts.length >= 12) break; // ~700 km is plenty
      }
      final g = await compute(_Graph.fromOverpass, parts);
      if (g.lat.isEmpty) throw 'no roads';
      await PlaceDisk.write(s, 'v1', g.toText());
      _g = g;
      sig = s;
      status = '';
      return true;
    } catch (_) {
      status = '';
      return false;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  static Future<String> _ask(String q) async => jsonEncode(await ask(q, ms: 150000));

  /// Asks OpenStreetMap's road data (Overpass) question [q]: the next server when one is busy.
  static Future<dynamic> ask(String q, {int ms = 40000}) async {
    Object? last;
    for (final u in _op) {
      try {
        return await Net.postForm(u, 'data=${Uri.encodeComponent(q)}', ms: ms);
      } catch (e) {
        last = e;
      }
    }
    throw last ?? 'overpass';
  }

  /// The way from [a] to [b] on the saved roads (null when either point is off the saved corridor).
  Future<Leg?> route(LL a, LL b) async {
    final g = _g;
    if (g == null) return null;
    return g.route(a, b);
  }
}

/// A road graph: node coordinates and edges with length, road kind and name.
class _Graph {
  final List<double> lat = [], lng = [];
  final List<List<int>> adj = []; // node → edge indexes
  final List<int> eTo = [], eCls = [], eName = [];
  final List<double> eLen = [];
  final List<String> names = [''];

  int _node(double a, double o) {
    lat.add(a);
    lng.add(o);
    adj.add([]);
    return lat.length - 1;
  }

  void _edge(int f, int t, double m, int cls, int name) {
    eTo.add(t);
    eLen.add(m);
    eCls.add(cls);
    eName.add(name);
    adj[f].add(eTo.length - 1);
  }

  static _Graph fromOverpass(List<String> parts) {
    final g = _Graph();
    final idx = <int, int>{};
    final nameIdx = <String, int>{'': 0};
    final ways = <Map<String, dynamic>>[];
    final pos = <int, (double, double)>{};
    for (final txt in parts) {
      for (final e in asList(asMap(jsonDecode(txt))['elements'])) {
        final m = asMap(e);
        if (m['type'] == 'node') {
          pos[toI(m['id'])] = (toD(m['lat']), toD(m['lon']));
        } else if (m['type'] == 'way') {
          ways.add(m);
        }
      }
    }
    final seenWay = <int>{};
    for (final w in ways) {
      if (!seenWay.add(toI(w['id']))) continue;
      final tags = asMap(w['tags']);
      final hw = toS(tags['highway']);
      final cls = OfflineRouter._classes.indexOf(hw);
      if (cls < 0) continue;
      final nm = [toS(tags['ref']), toS(tags['name:en']).isNotEmpty ? toS(tags['name:en']) : toS(tags['name'])]
          .where((x) => x.isNotEmpty)
          .join(' ');
      final ni = nameIdx.putIfAbsent(nm, () {
        g.names.add(nm);
        return g.names.length - 1;
      });
      final ow = toS(tags['oneway']);
      final oneway = ow == 'yes' || ow == '1' || hw == 'motorway' || toS(tags['junction']) == 'roundabout';
      final back = ow == '-1';
      final nds = asList(w['nodes']).map(toI).toList();
      for (var k = 1; k < nds.length; k++) {
        final p0 = pos[nds[k - 1]], p1 = pos[nds[k]];
        if (p0 == null || p1 == null) continue;
        final a = idx.putIfAbsent(nds[k - 1], () => g._node(p0.$1, p0.$2));
        final b = idx.putIfAbsent(nds[k], () => g._node(p1.$1, p1.$2));
        final m = hav(p0.$1, p0.$2, p1.$1, p1.$2) * 1000;
        if (!back) g._edge(a, b, m, cls, ni);
        if (!oneway || back) g._edge(b, a, m, cls, ni);
      }
    }
    return g;
  }

  String toText() => jsonEncode({
        'v': 1,
        'n': [for (var i = 0; i < lat.length; i++) [(lat[i] * 1e5).round(), (lng[i] * 1e5).round()]],
        'e': [
          for (var f = 0; f < adj.length; f++)
            for (final e in adj[f]) [f, eTo[e], eLen[e].round(), eCls[e], eName[e]]
        ],
        'names': names,
      });

  static _Graph fromText(String txt) {
    final j = asMap(jsonDecode(txt));
    final g = _Graph();
    for (final n in asList(j['n'])) {
      final l = asList(n);
      g._node(toD(l[0]) / 1e5, toD(l[1]) / 1e5);
    }
    g.names
      ..clear()
      ..addAll(asList(j['names']).map(toS));
    if (g.names.isEmpty) g.names.add('');
    for (final e in asList(j['e'])) {
      final l = asList(e);
      g._edge(toI(l[0]), toI(l[1]), toD(l[2]), toI(l[3]), toI(l[4]));
    }
    return g;
  }

  int _nearest(LL p, {double maxKm = 2}) {
    var best = -1;
    var bd = double.infinity;
    final k = math.cos(p.a * math.pi / 180);
    for (var i = 0; i < lat.length; i++) {
      if (adj[i].isEmpty) continue;
      final dy = lat[i] - p.a, dx = (lng[i] - p.o) * k;
      final d = dy * dy + dx * dx;
      if (d < bd) {
        bd = d;
        best = i;
      }
    }
    if (best < 0 || hav(p.a, p.o, lat[best], lng[best]) > maxKm) return -1;
    return best;
  }

  double _sp(int cls) => (OfflineRouter._speed[OfflineRouter._classes[cls]] ?? 25) / 3.6; // m/s

  Leg? route(LL a, LL b) {
    final s = _nearest(a, maxKm: 1.5), t = _nearest(b, maxKm: 30);
    if (s < 0 || t < 0) return null;
    // A*: time in seconds, straight line at 80 km/h as the estimate
    final n = lat.length;
    final dist = List<double>.filled(n, double.infinity);
    final prevE = List<int>.filled(n, -1), prevN = List<int>.filled(n, -1);
    final heap = _Heap();
    dist[s] = 0;
    double h(int i) => hav(lat[i], lng[i], lat[t], lng[t]) * 1000 / (80 / 3.6);
    heap.push(s, h(s));
    var steps = 0;
    while (heap.isNotEmpty) {
      final u = heap.pop();
      if (u == t) break;
      if (++steps > 400000) return null;
      for (final e in adj[u]) {
        final v = eTo[e];
        final nd = dist[u] + eLen[e] / _sp(eCls[e]);
        if (nd < dist[v]) {
          dist[v] = nd;
          prevE[v] = e;
          prevN[v] = u;
          heap.push(v, nd + h(v));
        }
      }
    }
    if (dist[t] == double.infinity) return null;
    final path = <int>[], edges = <int>[];
    for (var x = t; x != -1; x = prevN[x]) {
      path.add(x);
      if (prevE[x] >= 0) edges.add(prevE[x]);
    }
    final nodes = path.reversed.toList(), es = edges.reversed.toList();
    final pts = <LL>[a, for (final i in nodes) LL(lat[i], lng[i])];
    if (havLL(pts.last, b) > .03) pts.add(b);
    var m = 0.0;
    for (final e in es) {
      m += eLen[e];
    }
    return Leg(pts, m / 1000, dist[t] / 60, _steps(nodes, es), src: 'offline');
  }

  /// Turn-by-turn from the path: a step wherever the road name changes or the road bends sharply at a junction.
  List<RStep> _steps(List<int> nodes, List<int> es) {
    final out = <RStep>[];
    if (es.isEmpty) return [RStep('Arrive at your destination', 0, 'arrive', '')];
    String nm(int e) => names[eName[e]];
    double brg(int f, int t) => bearing(LL(lat[f], lng[f]), LL(lat[t], lng[t]));
    var acc = 0.0;
    out.add(RStep(nm(es.first).isNotEmpty ? 'Start on ${nm(es.first)}' : 'Start', 0, 'depart', ''));
    for (var k = 0; k < es.length; k++) {
      acc += eLen[es[k]];
      if (k == es.length - 1) break;
      final at = nodes[k + 1];
      final b0 = brg(nodes[k], at), b1 = brg(at, nodes[k + 2]);
      final turn = ((b1 - b0 + 540) % 360) - 180; // -180..180, + = right
      final junction = adj[at].length > 2;
      final newName = nm(es[k + 1]) != nm(es[k]);
      if (!(junction && (turn.abs() > 35 || (newName && turn.abs() > 12)))) continue;
      final mod = turn.abs() > 150
          ? 'uturn'
          : turn.abs() > 110
              ? (turn > 0 ? 'sharp right' : 'sharp left')
              : turn.abs() > 35
                  ? (turn > 0 ? 'right' : 'left')
                  : (turn > 0 ? 'slight right' : 'slight left');
      out.last.d = acc;
      acc = 0;
      final road = nm(es[k + 1]);
      out.add(RStep('${mod == 'uturn' ? 'Make a U-turn' : 'Turn $mod'}${road.isNotEmpty ? ' onto $road' : ''}', 0, 'turn', mod));
    }
    out.last.d = acc;
    out.add(RStep('Arrive at your destination', 0, 'arrive', ''));
    return out;
  }
}

/// Min-heap of (node, priority).
class _Heap {
  final _n = <int>[];
  final _p = <double>[];
  bool get isNotEmpty => _n.isNotEmpty;

  void push(int n, double p) {
    _n.add(n);
    _p.add(p);
    var i = _n.length - 1;
    while (i > 0) {
      final up = (i - 1) >> 1;
      if (_p[up] <= _p[i]) break;
      _swap(i, up);
      i = up;
    }
  }

  int pop() {
    final top = _n.first;
    final ln = _n.removeLast(), lp = _p.removeLast();
    if (_n.isNotEmpty) {
      _n[0] = ln;
      _p[0] = lp;
      var i = 0;
      while (true) {
        final l = 2 * i + 1, r = l + 1;
        var m = i;
        if (l < _n.length && _p[l] < _p[m]) m = l;
        if (r < _n.length && _p[r] < _p[m]) m = r;
        if (m == i) break;
        _swap(i, m);
        i = m;
      }
    }
    return top;
  }

  void _swap(int a, int b) {
    final tn = _n[a], tp = _p[a];
    _n[a] = _n[b];
    _p[a] = _p[b];
    _n[b] = tn;
    _p[b] = tp;
  }
}
