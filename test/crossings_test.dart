import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_map_app/core/crossings.dart';
import 'package:flutter_map_app/core/models.dart';
import 'package:flutter_map_app/core/util.dart';
import 'package:flutter_map_app/ui/bike_icons.dart';
import 'package:flutter_map_app/ui/vehicle_sprites.dart';
import 'package:flutter_test/flutter_test.dart';

/// A point [x] metres east and [y] metres north of a place near Dharmapuri.
LL at(double x, double y) => LL(12.11 + y / 110540, 78.151 + x / (111320 * math.cos(12.11 * math.pi / 180)));

/// A divided road: north on x = 0, south on x = 9, joined only at y = 900 and y = -600; a side road to the east that
/// joins only the southbound side; an ordinary two-way road at x = 2000.
RoadGraph roads() {
  final g = RoadGraph();
  var id = 0;
  int n(double x, double y) => g.node(++id, at(x, y));
  const ys = [-600.0, -300.0, 0.0, 150.0, 400.0, 650.0, 900.0, 1200.0];
  final up = [for (final y in ys) n(0, y)], down = [for (final y in ys) n(9, y)];
  g.road(up, 1);
  g.road(down.reversed.toList(), 1);
  g.road([up[6], down[6]], 0);
  g.road([down[0], up[0]], 0);
  g.road([down[3], n(80, 155), n(300, 170)], 0);
  g.road([n(2000, 0), n(2000, 500)], 0);
  return g;
}

/// Drives through [p] (metres) with a fix every 5 m; returns the turns found.
List<MadeTurn> drive(List<(double, double)> p) {
  final f = TurnFinder();
  final out = <MadeTurn>[];
  var t = 0;
  for (var i = 0; i + 1 < p.length; i++) {
    final a = p[i], b = p[i + 1];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2, d = math.sqrt(dx * dx + dy * dy);
    final h = (math.atan2(dx, dy) * 180 / math.pi + 360) % 360;
    for (var s = 0.0; s < d; s += 5) {
      final m = f.add(Fix(at(a.$1 + dx * s / d, a.$2 + dy * s / d), h, 5, 6, t += 1000));
      if (m != null) out.add(m);
    }
  }
  return out;
}

List<(double, double)> uTurn(double y) => [(0, y - 200), (0, y), (3, y + 4), (6, y + 4), (9, y), (9, y - 200)];

void main() {
  group('learning a road crossing', () {
    Crossing? learn(List<(double, double)> p) {
      final t = drive(p);
      return t.isEmpty ? null : findCrossing(t.last, roads(), 'x');
    }

    test('a U-turn through a gap the map does not have', () {
      final x = learn(uTurn(200))!;
      expect(x.uturn, isTrue);
      expect(havLL(x.mid, at(4.5, 202)) * 1000, lessThan(8));
      expect(havLL(x.a, x.b) * 1000, closeTo(9, 1));
    });
    test('across to a side road on the other side', () {
      final x = learn([(0, 0), (0, 150), (80, 155), (300, 170)])!;
      expect(x.uturn, isFalse);
    });
    test('nothing to learn at an opening the map has', () => expect(learn(uTurn(898)), isNull));
    test('nothing to learn when turning round on a two-way road', () {
      expect(drive([(2000, 0), (2000, 300), (2003, 300), (2003, 100)]), isNotEmpty);
      expect(learn([(2000, 0), (2000, 300), (2003, 300), (2003, 100)]), isNull);
    });
    test('nothing to learn when riding back on the wrong side', () {
      expect(learn([(0, 0), (0, 200), (1.5, 200), (1.5, 0)]), isNull);
    });
    test('driven again: the same crossing, also the other way round', () {
      final x = learn(uTurn(200))!, y = learn(uTurn(206))!;
      expect(x.same(y), isTrue);
      expect(x.same(y.back()), isTrue);
      expect(x.same(learn(uTurn(300))!), isFalse);
      x.merge(y.back());
      expect(x.n, 2);
      expect(angDiff(x.hIn, 0), lessThan(5));
    });
  });

  group('routes over a crossing', () {
    final x = Crossing('c', at(0, 200), at(9, 200), 0, 180);
    RouteAlt long({bool stop = false}) {
      final pts = [at(0, -100), at(0, 150), at(0, 900), at(9, 900), at(9, 150), at(9, -300)];
      var km = 0.0;
      for (var i = 1; i < pts.length; i++) {
        km += havLL(pts[i - 1], pts[i]);
      }
      return RouteAlt(pts, km, km * 2, [
        RStep('Start', 1000, 'depart', ''),
        stop ? RStep('Arrive at your stop', 1209, 'arrive', '') : RStep('Make a U-turn onto Old NH7', 1209, 'turn', 'uturn'),
        RStep('Arrive at your destination', 0, 'arrive', ''),
      ], legs: [KmMin(km, km * 2)])
        ..sl = [[0, 60], [3, 50]];
    }

    test('the long way round is cut, with the right directions', () {
      final p = long(), r = useCrossings(p, [x]);
      expect(r.km, closeTo(.809, .01));
      expect(r.min, closeTo(r.km * 2, .01));
      expect(r.steps.map((s) => s.m), ['', 'uturn', '']);
      expect(r.steps[1].x, 'Make a U-turn at the road crossing onto Old NH7');
      expect(r.steps[0].d, closeTo(300, 3));
      expect(r.xs.keys, ['c']);
      expect((r as RouteAlt).legs.single.km, closeTo(r.km, .001));
      expect(r.limitAt(0), 60);
      expect(r.limitAt(r.pts.length - 2), 50);
      expect(identical(useCrossings(r, [x]), r), isTrue);
    });
    test('stored the other way round: the same', () => expect(useCrossings(long(), [x.back()]).km, closeTo(.809, .01)));
    test('not changed: already past it, elsewhere, or a stop in between', () {
      final p = long(), s = long(stop: true);
      expect(identical(useCrossings(p, [x], after: 400), p), isTrue);
      expect(identical(useCrossings(p, [Crossing('d', at(0, 2000), at(9, 2000), 0, 180)]), p), isTrue);
      expect(identical(useCrossings(s, [x]), s), isTrue);
    });
  });

  group('3D vehicle pictures', () {
    test('every vehicle in the picker has its picture and its sheet', () {
      for (final v in [...VehicleIcons.bikes, ...VehicleIcons.cars]) {
        expect(File(v.$2).existsSync(), isTrue, reason: v.$2);
        expect(File(v.$2.replaceAll('.png', '_3d.webp')).existsSync(), isTrue, reason: v.$2);
      }
    });
    test('driving straight on: one picture, seen from behind', () {
      expect(VehicleSprites.frames(0), [(cell: 24, alpha: 1.0)]);
    });
    test('there is a picture for every direction', () {
      for (var y = -360.0; y <= 360; y += .7) {
        for (final f in VehicleSprites.frames(y)) {
          expect(f.cell, inInclusiveRange(0, VehicleSprites.count - 1), reason: '$y');
          expect(f.alpha, inInclusiveRange(0, 1));
        }
      }
    });
  });
}
