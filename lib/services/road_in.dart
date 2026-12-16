import 'dart:math' as math;

import '../core/util.dart';

/// The chosen road to the destination, as seen by the trip's places: how far you have driven when you reach each
/// place **on this road**. Every road comes in from its own side, so each one gives its own visiting order.
///
/// [gates] are points of the road where you could leave it for a place (the closest point to every place, and a
/// few in between up to its end), with the km driven from home until there.
class RoadIn {
  final List<(LL, double)> gates;
  const RoadIn(this.gates);

  /// [km] = the road's length by the router (the line on the map is a little shorter). Null without a road or places.
  static RoadIn? of(List<LL> pts, double km, List<LL> places, {int max = 14}) {
    if (pts.length < 2 || places.isEmpty || max < 2) return null;
    final cum = List<double>.filled(pts.length, 0);
    for (var i = 1; i < pts.length; i++) {
      cum[i] = cum[i - 1] + havLL(pts[i - 1], pts[i]);
    }
    final len = cum.last;
    if (len <= 0) return null;
    final f = km > len ? km / len : 1.0;
    final at = <(LL, double)>[(pts.last, len)];
    var first = len;
    for (final p in places) {
      // the closest point of the road (on its segments, not just their ends)
      final k = math.cos(p.a * math.pi / 180) * 111.32;
      const kk = 110.54;
      var bd = double.infinity, bat = len;
      var on = pts.last;
      for (var j = 0; j + 1 < pts.length; j++) {
        final a = pts[j], b = pts[j + 1];
        final ax = (a.o - p.o) * k, ay = (a.a - p.a) * kk, dx = (b.o - a.o) * k, dy = (b.a - a.a) * kk;
        final l2 = dx * dx + dy * dy;
        final t = l2 > 0 ? (-(ax * dx + ay * dy) / l2).clamp(0.0, 1.0).toDouble() : 0.0;
        final px = ax + t * dx, py = ay + t * dy, d = px * px + py * py;
        if (d < bd) {
          bd = d;
          bat = cum[j] + t * (cum[j + 1] - cum[j]);
          on = LL(a.a + t * (b.a - a.a), a.o + t * (b.o - a.o));
        }
      }
      at.add((on, bat));
      first = math.min(first, bat);
    }
    // a few more between the first one and the end: in the hills the closest point is not always where the side road starts
    for (var q = 1; q < 5; q++) {
      final want = first + (len - first) * q / 5;
      final i = cum.indexWhere((c) => c >= want);
      if (i > 0) at.add((pts[i], cum[i]));
    }
    at.sort((x, y) => x.$2.compareTo(y.$2));
    final out = <(LL, double)>[];
    for (final g in at) {
      if (out.isEmpty || g.$2 - out.last.$2 > .7) out.add(g);
    }
    final n = out.length;
    final keep = n <= max ? out : [for (var i = 0; i < max; i++) out[(i * (n - 1) / (max - 1)).round()]];
    return RoadIn([for (final g in keep) (g.$1, g.$2 * f)]);
  }

  /// Km from home to [p] on this road: drive to the best gate, then [off] km from there to the place.
  double kmTo(LL p, double Function(LL gate, LL p) off) {
    var best = double.infinity;
    for (final g in gates) {
      best = math.min(best, g.$2 + off(g.$1, p));
    }
    return best;
  }

  /// Different for every road (the visiting orders are remembered per road).
  String get sig => gates.map((g) => '${g.$1.a.toStringAsFixed(4)},${g.$1.o.toStringAsFixed(4)},${g.$2.toStringAsFixed(1)}').join(';');
}
