import 'dart:math' as math;

import '../core/util.dart';
import 'net.dart';

/// Height along a route: climb and descent, highest and lowest point (useful for bikers on ghat roads).
class Profile {
  final List<double> km, m; // distance along the route, height (metres)
  final double climb, descent, top, low;
  Profile(this.km, this.m, this.climb, this.descent, this.top, this.low);
}

/// Elevation profile from Open-Meteo's free elevation API (no key; 100 points per request).
class Elevation {
  static final Map<String, Profile> _c = {};

  static String _sig(List<LL> p) =>
      '${p.length}:${p.first.a.toStringAsFixed(4)},${p.first.o.toStringAsFixed(4)}>${p.last.a.toStringAsFixed(4)},${p.last.o.toStringAsFixed(4)}';

  static Future<Profile?> of(List<LL> pts) async {
    if (pts.length < 2) return null;
    final sig = _sig(pts);
    final hit = _c[sig];
    if (hit != null) return hit;
    if (!Net.online) return null;
    // ~200 points evenly along the road
    final cum = <double>[0];
    for (var i = 1; i < pts.length; i++) {
      cum.add(cum.last + havLL(pts[i - 1], pts[i]));
    }
    final total = cum.last;
    if (total < .2) return null;
    const n = 200;
    final sm = <LL>[], km = <double>[];
    var j = 0;
    for (var k = 0; k < n; k++) {
      final d = total * k / (n - 1);
      while (j < cum.length - 2 && cum[j + 1] < d) {
        j++;
      }
      final seg = cum[j + 1] - cum[j];
      final t = seg > 0 ? ((d - cum[j]) / seg).clamp(0.0, 1.0) : 0.0;
      sm.add(LL(pts[j].a + (pts[j + 1].a - pts[j].a) * t, pts[j].o + (pts[j + 1].o - pts[j].o) * t));
      km.add(d);
    }
    final m = <double>[];
    for (var k = 0; k < sm.length; k += 100) {
      final part = sm.sublist(k, math.min(sm.length, k + 100));
      final j2 = asMap(await Net.getJson(
          'https://api.open-meteo.com/v1/elevation?latitude=${part.map((p) => p.a.toStringAsFixed(5)).join(',')}'
          '&longitude=${part.map((p) => p.o.toStringAsFixed(5)).join(',')}',
          ms: 15000));
      m.addAll(asList(j2['elevation']).map((v) => toD(v)));
    }
    if (m.length != sm.length) return null;
    // climb / descent with a 3 m dead band, so GPS-like noise doesn't add up
    var up = 0.0, down = 0.0, ref = m.first;
    for (final h in m.skip(1)) {
      if (h - ref > 3) {
        up += h - ref;
        ref = h;
      } else if (ref - h > 3) {
        down += ref - h;
        ref = h;
      }
    }
    final p = Profile(km, m, up, down, m.reduce(math.max), m.reduce(math.min));
    if (_c.length > 20) _c.clear();
    _c[sig] = p;
    return p;
  }
}
