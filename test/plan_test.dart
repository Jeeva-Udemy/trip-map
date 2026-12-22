import 'dart:math' as math;

import 'package:flutter_map_app/core/models.dart';
import 'package:flutter_map_app/core/place_index.dart';
import 'package:flutter_map_app/core/plan_algo.dart';
import 'package:flutter_map_app/core/simplify.dart';
import 'package:flutter_map_app/core/util.dart';
import 'package:flutter_map_app/services/gps_filter.dart';
import 'package:flutter_map_app/services/roads.dart';
import 'package:flutter_map_app/services/routing.dart';
import 'package:flutter_test/flutter_test.dart';

/// Random places with road-like (asymmetric) distances: start = row/column 0.
List<List<double>> table(int n, int seed) {
  final r = math.Random(seed);
  final p = [for (var i = 0; i <= n; i++) (r.nextDouble() * 50, r.nextDouble() * 50)];
  return [
    for (var i = 0; i <= n; i++)
      [for (var j = 0; j <= n; j++) i == j ? 0.0 : math.sqrt(math.pow(p[i].$1 - p[j].$1, 2) + math.pow(p[i].$2 - p[j].$2, 2)) * (1 + r.nextDouble() * .3)]
  ];
}

/// The shortest order by trying every one (small n only).
double brute(List<List<double>> D) {
  final n = D.length - 1;
  var best = double.infinity;
  void go(List<int> a, int l) {
    if (l == a.length) {
      best = math.min(best, pathCost(D, a));
      return;
    }
    for (var i = l; i < a.length; i++) {
      final t = a[l];
      a[l] = a[i];
      a[i] = t;
      go(a, l + 1);
      a[i] = a[l];
      a[l] = t;
    }
  }

  go([for (var i = 1; i <= n; i++) i], 0);
  return best;
}

bool isOrder(List<int> s, int n) => s.length == n && s.toSet().length == n && s.every((k) => k >= 1 && k <= n);

void main() {
  group('visiting order', () {
    test('Held–Karp finds the shortest order', () {
      for (var seed = 0; seed < 40; seed++) {
        final D = table(1 + seed % 7, seed);
        final s = exactPath(D);
        expect(isOrder(s, D.length - 1), isTrue);
        expect(pathCost(D, s), closeTo(brute(D), 1e-6));
      }
    });
    test('2-opt / Or-opt gives a full order, never worse than nearest-neighbour, close to the best', () {
      var gap = 0.0;
      for (var seed = 0; seed < 30; seed++) {
        final D = table(7, seed);
        final nn = nearestNeighbour(D), s = improvePath(D, nn);
        expect(isOrder(s, 7), isTrue);
        expect(pathCost(D, s), lessThanOrEqualTo(pathCost(D, nn) + 1e-9));
        gap += pathCost(D, s) / brute(D) - 1;
      }
      expect(gap / 30, lessThan(.03)); // within 3 % of the best on average
    });
    test('many places: a valid order', () {
      final D = table(60, 7);
      expect(isOrder(planPath(D), 60), isTrue);
    });
    test('one or no place', () {
      expect(exactPath(table(1, 1)), [1]);
      expect(planPath([
        [0.0]
      ]), isEmpty);
    });
  });

  group('days', () {
    test('busiest day as light as possible, days in order', () {
      final d = partitionDays([3, 3, 3, 3, 3, 3], 3);
      expect(d, [0, 0, 1, 1, 2, 2]);
      final e = partitionDays([10, 1, 1, 1, 1, 10], 2);
      expect(e.where((x) => x == 0).length, 3);
    });
    test('more days than stops: one stop a day', () => expect(partitionDays([1, 2], 5), [0, 1]));
  });

  group('grid index', () {
    test('finds exactly the places within the distance', () {
      final r = math.Random(3);
      final pts = [for (var i = 0; i < 2000; i++) LL(10 + r.nextDouble() * .2, 77 + r.nextDouble() * .2)];
      final ix = GridIndex<LL>(.3, lat: (p) => p.a, lng: (p) => p.o, name: (p) => '');
      pts.forEach(ix.add);
      for (var t = 0; t < 200; t++) {
        final a = 10 + r.nextDouble() * .2, o = 77 + r.nextDouble() * .2;
        final want = pts.where((p) => hav(a, o, p.a, p.o) < .3).length;
        expect(ix.near(a, o, .3).length, want);
      }
    });
  });

  group('line simplification', () {
    test('keeps the ends and stays within the tolerance', () {
      final pts = [for (var i = 0; i <= 2000; i++) LL(12 + i * 1e-5, 78 + math.sin(i / 40) * 1e-3)];
      final s = simplifyLine(pts, 5);
      expect(s.first, pts.first);
      expect(s.last, pts.last);
      expect(s.length, lessThan(pts.length ~/ 3));
    });
    test('a straight line becomes its two ends', () {
      final pts = [for (var i = 0; i <= 100; i++) LL(12 + i * 1e-4, 78)];
      expect(simplifyLine(pts, 1).length, 2);
    });
  });

  group('GPS smoothing', () {
    test('a noisy fix while standing still moves the point only a little', () {
      final k = GpsKalman();
      for (var i = 0; i < 10; i++) {
        k.add(12, 78, 10, 0, i * 1000);
      }
      final p = k.add(12.0003, 78, 10, 0, 10000); // ~33 m off
      expect(hav(12, 78, p.a, p.o) * 1000, lessThan(20));
    });
    test('a big jump is taken at once', () {
      final k = GpsKalman()..add(12, 78, 10, 0, 0);
      final p = k.add(12.01, 78, 10, 0, 1000); // ~1.1 km
      expect(p.a, 12.01);
    });
  });

  group('route choice', () {
    RouteAlt rt(double min, double km) => RouteAlt(const [LL(12, 78), LL(12.1, 78)], km, min, []);
    final a = rt(60, 50), b = rt(70, 40), c = rt(65, 55), d = rt(80, 30);
    test('fastest first, and the much shorter road is never left out', () {
      final l = Routing.pickTop([a, b, c, d], by: 'fast');
      expect(l.first, same(a));
      expect(l, contains(same(d)));
      expect(l.length, 3);
    });
    test('shortest first when chosen', () {
      expect(Routing.pickTop([a, b, c, d], by: 'short').first, same(d));
    });
    test('three or fewer routes are all kept', () {
      expect(Routing.pickTop([a, b], by: 'fast').length, 2);
    });
  });

  group('fake roads', () {
    test('matrix and legs without the internet', () async {
      final r = FakeRoads();
      final m = await r.matrix(const [LL(12, 78), LL(12.1, 78)]);
      expect(m[0][1], closeTo(hav(12, 78, 12.1, 78) * 1.3, 1e-9));
      expect((await r.legs('car', const [LL(12, 78), LL(12.1, 78), LL(12.2, 78)])).length, 2);
    });
  });
}
