import 'dart:math' as math;

import 'models.dart';
import 'util.dart';

/// Road crossings the map does not have (a gap in the median, a way across to a side road), learned from driving.
///
///  1. [TurnFinder] watches the GPS fixes and reports a U-turn or a turn.
///  2. [findCrossing] compares it with the map's roads ([RoadGraph]): you got from one road to the other in a few
///     metres, but on the map's roads it is a long way round → the map is missing a crossing there.
///  3. [useCrossings] shortens a route that goes the long way round past a known crossing.
///
/// Only calculations here (no internet, no storage): see services/crossings.dart for those.

/// Angle between two directions (0..180).
double angDiff(double a, double b) => ((b - a + 540) % 360 - 180).abs();

/// Turn from direction [a] to [b]: -180..180, + = to the right.
double angTurn(double a, double b) => (b - a + 540) % 360 - 180;

/// The middle direction of several.
double angMean(List<double> hs) {
  var x = 0.0, y = 0.0;
  for (final h in hs) {
    x += math.cos(h * math.pi / 180);
    y += math.sin(h * math.pi / 180);
  }
  return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
}

double _m(LL a, LL b) => havLL(a, b) * 1000;

/// A known crossing: from [a] on one road (driving [hIn]) to [b] on the other (driving on [hOut]).
class Crossing {
  final String id;
  LL a, b;
  double hIn, hOut;

  /// How many times it was driven, and how many times in a row a route asked for it and it was not taken.
  int n, miss;

  /// Learned on this phone (else: from other drivers), and sent to the server.
  bool own, sent;
  Crossing(this.id, this.a, this.b, this.hIn, this.hOut, {this.n = 1, this.miss = 0, this.own = true, this.sent = false});

  bool get uturn => angDiff(hIn, hOut) >= 140;
  LL get mid => LL((a.a + b.a) / 2, (a.o + b.o) / 2);

  /// The same crossing driven the other way.
  Crossing back() => uturn ? Crossing(id, b, a, hOut, hIn) : Crossing(id, b, a, (hOut + 180) % 360, (hIn + 180) % 360);

  bool same(Crossing x) {
    if (_m(mid, x.mid) > 30 || uturn != x.uturn) return false;
    bool eq(Crossing p, Crossing q) => angDiff(p.hIn, q.hIn) < 40 && angDiff(p.hOut, q.hOut) < 40;
    return eq(this, x) || eq(back(), x);
  }

  /// Driven again: the position gets more exact.
  void merge(Crossing x) {
    final y = angDiff(hIn, x.hIn) < 40 && angDiff(hOut, x.hOut) < 40 ? x : x.back();
    final w = 1 / (math.min(n, 9) + 1);
    a = LL(a.a + (y.a.a - a.a) * w, a.o + (y.a.o - a.o) * w);
    b = LL(b.a + (y.b.a - b.a) * w, b.o + (y.b.o - b.o) * w);
    n++;
    miss = 0;
  }

  Map<String, dynamic> toJson() => {
        'id': id, 'a': a.toJson(), 'b': b.toJson(), 'hi': hIn, 'ho': hOut, 'n': n, 'miss': miss,
        'own': own, 'sent': sent,
      };
  static Crossing fromJson(dynamic v) {
    final j = asMap(v);
    return Crossing(toS(j['id']), LL.fromJson(j['a']), LL.fromJson(j['b']), toD(j['hi']), toD(j['ho']),
        n: toI(j['n'], 1), miss: toI(j['miss']), own: j['own'] == true, sent: j['sent'] == true);
  }
}

/// One GPS fix while moving.
class Fix {
  final LL p;
  final double h, spd, acc;
  final int t;
  const Fix(this.p, this.h, this.spd, this.acc, this.t);
}

/// A U-turn or a turn you just made.
class MadeTurn {
  /// The last point on the first road, the first one on the second road, and the far end of the turn between them.
  final LL inP, outP, apex;
  final double hIn, hOut;

  /// Metres driven in between, and how far to the right (+) or left (-) of the first road you came out.
  final double travelled, shift;
  const MadeTurn(this.inP, this.outP, this.apex, this.hIn, this.hOut, this.travelled, this.shift);
  bool get uturn => angDiff(hIn, hOut) >= 140;

  Map<String, dynamic> toJson() => {
        'i': inP.toJson(), 'o': outP.toJson(), 'x': apex.toJson(), 'hi': hIn, 'ho': hOut, 'd': travelled, 's': shift,
      };
  static MadeTurn fromJson(dynamic v) {
    final j = asMap(v);
    return MadeTurn(LL.fromJson(j['i']), LL.fromJson(j['o']), LL.fromJson(j['x']), toD(j['hi']), toD(j['ho']),
        toD(j['d']), toD(j['s']));
  }
}

/// Finds turns in the GPS fixes: a steady stretch, a change of direction within a few metres, a steady stretch.
class TurnFinder {
  static const double _steady = 18; // metres of driving straight before and after
  static const double _within = 80; // metres the turn itself may take
  final List<Fix> _f = [];
  final List<double> _c = []; // metres driven up to each fix
  double _lastOut = -1;

  void reset() {
    _f.clear();
    _c.clear();
    _lastOut = -1;
  }

  /// Adds a fix; returns the turn when one was just completed.
  MadeTurn? add(Fix x) {
    if (x.acc > 25 || x.spd < 1.2 || x.h.isNaN) return null; // standing still, or the GPS is not sure
    if (_f.isNotEmpty && (x.t - _f.last.t > 120000 || _m(_f.last.p, x.p) > 80)) reset();
    _c.add(_f.isEmpty ? 0.0 : _c.last + _m(_f.last.p, x.p));
    _f.add(x);
    while (_f.length > 4 && _c.last - _c.first > 300) {
      _f.removeAt(0);
      _c.removeAt(0);
    }
    final e = _f.length - 1;
    // the steady stretch you are on now starts at j
    var j = e;
    while (j > 0 && angDiff(_f[j - 1].h, x.h) <= 20) {
      j--;
    }
    if (e - j < 2 || _c[e] - _c[j] < _steady || _c[j] <= _lastOut + 5) return null;
    final hOut = angMean([for (var k = j; k <= e; k++) _f[k].h]);
    var bi = -1, bk = -1;
    var bh = 0.0;
    for (var i = j - 1; i >= 2 && _c[j] - _c[i] <= _within; i--) {
      var k = i;
      while (k > 0 && angDiff(_f[k - 1].h, _f[i].h) <= 20 && _c[i] - _c[k] < 60) {
        k--;
      }
      if (i - k < 2 || _c[i] - _c[k] < _steady) continue;
      final h = angMean([for (var q = k; q <= i; q++) _f[q].h]);
      final d = angDiff(h, hOut);
      if (d < 60) continue;
      if (bi < 0 || (angDiff(bh, hOut) < 140 && d >= 140)) {
        bi = i;
        bk = k;
        bh = h;
      }
      if (angDiff(bh, hOut) >= 140) break;
    }
    if (bi < 0) return null;
    _lastOut = _c[j];
    // how far each point is ahead of / beside the line you came in on
    final p0 = _f[bi].p;
    double ahead(LL q) => _m(p0, q) * math.cos((bearing(p0, q) - bh) * math.pi / 180);
    double beside(LL q) => _m(p0, q) * math.sin((bearing(p0, q) - bh) * math.pi / 180);
    var ax = _f[bi].p;
    var am = 0.0;
    for (var k = bi; k <= j; k++) {
      final d = ahead(_f[k].p);
      if (d > am) {
        am = d;
        ax = _f[k].p;
      }
    }
    var sIn = 0.0, sOut = 0.0;
    for (var k = bk; k <= bi; k++) {
      sIn += beside(_f[k].p);
    }
    for (var k = j; k <= e; k++) {
      sOut += beside(_f[k].p);
    }
    return MadeTurn(p0, _f[j].p, ax, bh, hOut, _c[j] - _c[bi], sOut / (e - j + 1) - sIn / (bi - bk + 1));
  }
}

/// A point on a road of the graph: edge [e], [s] metres along it, [d] metres away from the point asked for.
class OnRoad {
  final int e;
  final double s, d;
  final LL p;
  const OnRoad(this.e, this.s, this.d, this.p);
}

/// The map's roads around one place, with their one-way directions.
class RoadGraph {
  final List<LL> pos = [];
  final List<int> from = [], to = [];
  final List<double> len = [], brg = [];
  final List<bool> two = []; // can be driven both ways
  final List<List<int>> out = [];
  final Map<int, int> _idx = {};

  int node(int id, LL p) {
    final k = _idx[id];
    if (k != null) return k;
    pos.add(p);
    out.add([]);
    _idx[id] = pos.length - 1;
    return pos.length - 1;
  }

  void _edge(int a, int b, bool both) {
    from.add(a);
    to.add(b);
    len.add(_m(pos[a], pos[b]));
    brg.add(bearing(pos[a], pos[b]));
    two.add(both);
    out[a].add(from.length - 1);
  }

  /// A road through [nodes]; [oneway]: 1 = only in this order, -1 = only the other way, 0 = both.
  void road(List<int> nodes, int oneway) {
    for (var k = 1; k < nodes.length; k++) {
      if (nodes[k] == nodes[k - 1]) continue;
      if (oneway >= 0) _edge(nodes[k - 1], nodes[k], oneway == 0);
      if (oneway <= 0) _edge(nodes[k], nodes[k - 1], oneway == 0);
    }
  }

  static const _noCars = {
    'footway', 'path', 'cycleway', 'steps', 'pedestrian', 'bridleway', 'corridor', 'construction', 'proposed',
    'platform', 'elevator', 'raceway',
  };

  /// From an Overpass answer (ways and their nodes).
  static RoadGraph fromOverpass(dynamic json) {
    final g = RoadGraph();
    final at = <int, LL>{};
    final els = asList(asMap(json)['elements']).map(asMap).toList();
    for (final e in els) {
      if (e['type'] == 'node') at[toI(e['id'])] = LL(toD(e['lat']), toD(e['lon']));
    }
    for (final e in els) {
      if (e['type'] != 'way') continue;
      final tags = asMap(e['tags']);
      final hw = toS(tags['highway']);
      if (hw.isEmpty || _noCars.contains(hw)) continue;
      final ow = toS(tags['oneway']);
      final one = ow == '-1'
          ? -1
          : (ow == 'yes' || ow == '1' || ow == 'true' || (ow != 'no' && (hw == 'motorway' || toS(tags['junction']) == 'roundabout')))
              ? 1
              : 0;
      final ns = <int>[];
      for (final v in asList(e['nodes'])) {
        final p = at[toI(v)];
        if (p != null) ns.add(g.node(toI(v), p));
      }
      g.road(ns, one);
    }
    return g;
  }

  /// The road nearest to [p] that can be driven in direction [h].
  OnRoad? match(LL p, double h, double maxM) {
    OnRoad? best;
    var bc = double.infinity;
    for (var e = 0; e < from.length; e++) {
      final d = angDiff(brg[e], h);
      if (d > 35 || len[e] <= 0) continue;
      final q = _near(p, pos[from[e]], pos[to[e]]);
      if (q.d > maxM) continue;
      final c = q.d + d * .15;
      if (c < bc) {
        bc = c;
        best = OnRoad(e, q.t * len[e], q.d, q.p);
      }
    }
    return best;
  }

  /// Metres by road from [a] to [b]; infinity when it is more than [max] or there is no way.
  double dist(OnRoad a, OnRoad b, double max) {
    if (a.e == b.e && b.s >= a.s) return b.s - a.s;
    final d = List<double>.filled(pos.length, double.infinity);
    final open = <int>{to[a.e]};
    d[to[a.e]] = len[a.e] - a.s;
    while (open.isNotEmpty) {
      var u = -1;
      for (final k in open) {
        if (u < 0 || d[k] < d[u]) u = k;
      }
      open.remove(u);
      if (d[u] > max) break;
      if (u == from[b.e]) return d[u] + b.s;
      for (final e in out[u]) {
        final v = to[e], nd = d[u] + len[e];
        if (nd < d[v]) {
          d[v] = nd;
          open.add(v);
        }
      }
    }
    return double.infinity;
  }
}

class _Near {
  final double t, d;
  final LL p;
  const _Near(this.t, this.d, this.p);
}

/// The point of the line [a]–[b] nearest to [p].
_Near _near(LL p, LL a, LL b) {
  final k = math.cos(p.a * math.pi / 180) * 111320;
  const kk = 110540.0;
  final ax = (a.o - p.o) * k, ay = (a.a - p.a) * kk, dx = (b.o - a.o) * k, dy = (b.a - a.a) * kk;
  final l2 = dx * dx + dy * dy;
  final t = l2 > 0 ? math.max(0.0, math.min(1.0, -(ax * dx + ay * dy) / l2)) : 0.0;
  final px = ax + t * dx, py = ay + t * dy;
  return _Near(t, math.sqrt(px * px + py * py), LL(p.a + py / kk, p.o + px / k));
}

/// The point [m] metres from [p] in direction [h].
LL _ahead(LL p, double h, double m) {
  final r = h * math.pi / 180;
  return LL(p.a + m * math.cos(r) / 110540, p.o + m * math.sin(r) / (111320 * math.cos(p.a * math.pi / 180)));
}

/// The crossing used for the turn [t], when the map [g] does not have it; null when the map already knows a way
/// there, or when it is not clear which roads you were on.
Crossing? findCrossing(MadeTurn t, RoadGraph g, String id) {
  final i = g.match(t.inP, t.hIn, 25), o = g.match(t.outP, t.hOut, 25);
  if (i == null || o == null) return null;
  // turning round on an ordinary two-way road needs no crossing
  if (t.uturn && (g.two[i.e] || g.two[o.e])) return null;
  final a = g.match(t.apex, t.hIn, 35), b = g.match(t.apex, t.hOut, 40);
  if (a == null || b == null) return null;
  final gap = _m(a.p, b.p);
  if (gap < 2 || gap > 60) return null;
  if (t.uturn) {
    // you must have come out on the other road's side: a rider who turns round and goes back on the wrong side of
    // the same road did not use a crossing
    final side = gap * math.sin((bearing(a.p, b.p) - t.hIn) * math.pi / 180);
    if (t.shift * side <= 0 || t.shift.abs() < math.max(3.5, side.abs() * .55)) return null;
  }
  // the map's way there, from 40 m before the turn to 40 m after it: the GPS can be some metres off along the road
  // too, so an opening close by is the same crossing
  final i2 = g.match(_ahead(t.inP, t.hIn, -40), t.hIn, 25) ?? i, o2 = g.match(_ahead(t.outP, t.hOut, 40), t.hOut, 25) ?? o;
  if (g.dist(i2, o2, 1500) <= math.max(150.0, gap * 3) + 80) return null;
  return Crossing(id, a.p, b.p, g.brg[a.e], g.brg[b.e]);
}

// ---------------------------------------------------------------- routes

class _Hit {
  int i; // segment of the route
  double s, d;
  LL p;
  _Hit(this.i, this.s, this.d, this.p);
}

List<double> _cum(List<LL> p) {
  final c = <double>[0];
  for (var i = 1; i < p.length; i++) {
    c.add(c[i - 1] + _m(p[i - 1], p[i]));
  }
  return c;
}

/// Where the route passes [q] (within [tol] metres) driving in direction [h].
List<_Hit> _hits(List<LL> pts, List<double> c, LL q, double h, double tol) {
  final res = <_Hit>[];
  var last = -9;
  for (var i = 0; i + 1 < pts.length; i++) {
    final a = pts[i], b = pts[i + 1];
    // quick check first: far away
    final lo = math.min(a.a, b.a) - .0005, hi = math.max(a.a, b.a) + .0005;
    if (q.a < lo || q.a > hi || q.o < math.min(a.o, b.o) - .0006 || q.o > math.max(a.o, b.o) + .0006) continue;
    final n = _near(q, a, b);
    if (n.d > tol || angDiff(bearing(a, b), h) > 40) continue;
    final x = _Hit(i, c[i] + n.t * (c[i + 1] - c[i]), n.d, n.p);
    if (last == i - 1 && res.isNotEmpty) {
      if (x.d < res.last.d) res[res.length - 1] = x;
    } else {
      res.add(x);
    }
    last = i;
  }
  return res;
}

/// The route [p] itself makes the turn [t] (nothing new to learn there).
bool routeMakes(Leg p, MadeTurn t) {
  if (p.pts.length < 2) return false;
  final c = _cum(p.pts);
  final o = _hits(p.pts, c, t.outP, t.hOut, 25);
  for (final i in _hits(p.pts, c, t.inP, t.hIn, 25)) {
    if (o.any((x) => x.s > i.s && x.s - i.s <= t.travelled + 80)) return true;
  }
  return false;
}

/// [p] shortened wherever it goes the long way round past one of the crossings [xs]; [p] itself when nothing
/// changes. Only the road after [after] metres is changed (while driving: what is still ahead).
Leg useCrossings(Leg p, List<Crossing> xs, {double after = 0}) {
  var r = p;
  for (var k = 0; k < 4; k++) {
    final n = _useOne(r, xs, after);
    if (identical(n, r)) break;
    r = n;
  }
  return r;
}

Leg _useOne(Leg p, List<Crossing> xs, double after) {
  if (p.pts.length < 2 || p.straight || xs.isEmpty) return p;
  final c = _cum(p.pts);
  final len = c.last;
  // where each step starts, in metres along the line (the router's own distances differ a little)
  var sum = 0.0;
  final at = <double>[];
  for (final t in p.steps) {
    at.add(sum);
    sum += t.d;
  }
  final sc = sum > 0 ? len / sum : 1.0;
  _Hit? bi, bo;
  Crossing? bx;
  var save = 0.0;
  for (final x0 in xs) {
    for (final x in [x0, x0.back()]) {
      final ins = _hits(p.pts, c, x.a, x.hIn, 14);
      if (ins.isEmpty) continue;
      final gap = _m(x.a, x.b);
      for (final o in _hits(p.pts, c, x.b, x.hOut, 14)) {
        for (final i in ins) {
          final d = o.s - i.s - gap;
          if (i.s < after || d < 120 || d <= save) continue;
          // never cut out a stop of the trip
          var stop = false;
          for (var j = 1; j < p.steps.length; j++) {
            final s = at[j] * sc;
            if (p.steps[j].y == 'arrive' && s > i.s - 5 && s < o.s + 5 && s < len - 1) stop = true;
          }
          if (stop) continue;
          save = d;
          bi = i;
          bo = o;
          bx = x;
        }
      }
    }
  }
  if (bi == null || bo == null || bx == null) return p;
  final i = bi, o = bo, x = bx;
  final pts = <LL>[...p.pts.sublist(0, i.i + 1), i.p, o.p, ...p.pts.sublist(o.i + 1)];
  final gap = _m(i.p, o.p);
  final f = (len - (o.s - i.s) + gap) / len;

  // directions: what comes before, the crossing, what comes after
  final steps = <RStep>[];
  var onto = '';
  double pos(int j) => at[j] * sc;
  RStep copy(RStep t, double d) => RStep(t.x, d, t.y, t.m, h: t.h, ln: t.ln);
  var nextAt = len;
  for (var j = 0; j < p.steps.length; j++) {
    if (pos(j) > o.s + 5) {
      nextAt = pos(j);
      break;
    }
  }
  var crossed = false;
  void cross() {
    crossed = true;
    final t = angTurn(x.hIn, x.hOut), w = t.abs();
    final m = w >= 140 ? 'uturn' : (w < 25 ? 'straight' : (w > 110 ? 'sharp ' : (w < 50 ? 'slight ' : '')) + (t > 0 ? 'right' : 'left'));
    final what = m == 'uturn' ? 'Make a U-turn' : (m == 'straight' ? 'Go straight' : 'Turn $m');
    steps.add(RStep('$what at the road crossing$onto', gap + nextAt - o.s, 'turn', m));
  }

  for (var j = 0; j < p.steps.length; j++) {
    final s = pos(j), e = j + 1 < p.steps.length ? pos(j + 1) : len;
    if (j == 0 || s < i.s - 5) {
      steps.add(copy(p.steps[j], math.min(e, i.s) - s));
      // a step that ends just before the crossing: the metres left still belong to it
      if (e > i.s - 5 && e < i.s) steps.last.d = i.s - s;
    } else if (s <= o.s + 5) {
      final k = p.steps[j].x.indexOf(' onto ');
      if (k > 0) onto = p.steps[j].x.substring(k);
    } else {
      if (!crossed) cross();
      steps.add(copy(p.steps[j], e - s));
    }
  }
  if (!crossed && p.steps.isNotEmpty) cross();

  // speed limits, segment by segment
  final lim = <int>[];
  if (p.sl.isNotEmpty) {
    for (var k = 0; k <= i.i; k++) {
      lim.add(p.limitAt(k));
    }
    lim.add(0);
    for (var k = o.i; k + 1 < p.pts.length; k++) {
      lim.add(p.limitAt(k));
    }
  }

  final km = p.km * f, min = p.min * f;
  final Leg r;
  if (p is RouteAlt) {
    final cut = i.i + 2 - o.i; // how far the points after the crossing moved up
    final legs = [for (final l in p.legs) KmMin(l.km, l.min)];
    var sk = 0.0;
    for (final l in legs) {
      sk += l.km;
      if (sk * 1000 >= i.s - 1) {
        l.min = l.km > 0 ? l.min * math.max(0.0, l.km - (p.km - km)) / l.km : l.min;
        l.km = math.max(0.0, l.km - (p.km - km));
        break;
      }
    }
    r = RouteAlt(pts, km, min, steps,
        legs: legs,
        via: p.via,
        delay: p.delay * f,
        free: p.free * f,
        traffic: [
          for (final t in p.traffic)
            if (t.i1 <= i.i) Tr(t.i0, t.i1, t.m) else if (t.i0 > o.i) Tr(t.i0 + cut, t.i1 + cut, t.m)
        ],
        src: p.src,
        major: p.major);
  } else {
    r = Leg(pts, km, min, steps, src: p.src);
  }
  if (lim.isNotEmpty) r.sl = Leg.slFrom(lim);
  r.xs = {for (final e in p.xs.entries) if (e.value < i.s) e.key: e.value, x.id: i.s};
  return r;
}
