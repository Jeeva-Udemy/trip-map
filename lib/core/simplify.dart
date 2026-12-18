import 'dart:math' as math;
import 'dart:typed_data';

import 'util.dart';

/// Douglas–Peucker line simplification: drops the points of a road line that lie within [tolM] metres of the
/// straight line between the points kept. A road from the router has a point every few metres; on screen only a
/// fraction of them is visible, and drawing fewer makes every map update lighter.
/// The first and last points are always kept. Iterative (no recursion), O(n log n) on typical roads.
List<LL> simplifyLine(List<LL> pts, double tolM) {
  final n = pts.length;
  if (n < 3 || tolM <= 0) return pts;
  // flat metres around the first point (accurate enough over a route)
  final k = math.cos(pts[0].a * math.pi / 180) * 111320, kk = 110540.0;
  final x = Float64List(n), y = Float64List(n);
  for (var i = 0; i < n; i++) {
    x[i] = (pts[i].o - pts[0].o) * k;
    y[i] = (pts[i].a - pts[0].a) * kk;
  }
  final keep = Uint8List(n)
    ..[0] = 1
    ..[n - 1] = 1;
  final t2 = tolM * tolM;
  final stack = <int>[0, n - 1];
  while (stack.isNotEmpty) {
    final b = stack.removeLast(), a = stack.removeLast();
    if (b - a < 2) continue;
    final dx = x[b] - x[a], dy = y[b] - y[a], l2 = dx * dx + dy * dy;
    var far = -1.0, at = -1;
    for (var i = a + 1; i < b; i++) {
      double d2;
      if (l2 == 0) {
        d2 = (x[i] - x[a]) * (x[i] - x[a]) + (y[i] - y[a]) * (y[i] - y[a]);
      } else {
        final t = (((x[i] - x[a]) * dx + (y[i] - y[a]) * dy) / l2).clamp(0.0, 1.0);
        final px = x[a] + t * dx - x[i], py = y[a] + t * dy - y[i];
        d2 = px * px + py * py;
      }
      if (d2 > far) {
        far = d2;
        at = i;
      }
    }
    if (far > t2) {
      keep[at] = 1;
      stack
        ..add(a)
        ..add(at)
        ..add(at)
        ..add(b);
    }
  }
  return [for (var i = 0; i < n; i++) if (keep[i] == 1) pts[i]];
}
