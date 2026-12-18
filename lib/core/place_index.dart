import 'dart:math' as math;

import 'util.dart';

/// Finds places close to a point, or with the same name, without comparing against every place.
///
/// Places are dropped into square grid cells a little bigger than [cellKm]; a point only needs its own cell and
/// the ones around it, so checking n places for duplicates takes about n steps instead of n × n.
class GridIndex<T> {
  final double cellKm;
  final double Function(T) lat, lng;
  final String Function(T) name;
  final _cells = <int, List<T>>{};
  final _names = <String, List<T>>{};

  /// Cell size (km), a little bigger than asked: the grid's km per degree and the distance formula differ slightly.
  late final double _size = cellKm * 1.05;

  /// East–west scale, fixed by the first point (taking each point's own latitude would shift whole columns).
  double? _cos0;

  GridIndex(this.cellKm, {required this.lat, required this.lng, required this.name});

  static const _off = 1 << 20;

  static double _cos(double a) => math.max(.05, math.cos(a * math.pi / 180));

  (int, int) _cell(double a, double o) {
    final c0 = _cos0 ??= _cos(a);
    return ((o * 111.32 * c0 / _size).floor(), (a * 111.32 / _size).floor());
  }

  static int _key(int x, int y) => (x + _off) * (2 * _off) + (y + _off);

  void add(T p) {
    final c = _cell(lat(p), lng(p));
    (_cells[_key(c.$1, c.$2)] ??= []).add(p);
    (_names[name(p).toLowerCase()] ??= []).add(p);
  }

  /// Places within [km] of (a, o) — [km] must not be more than [cellKm].
  Iterable<T> near(double a, double o, double km) sync* {
    assert(km <= cellKm);
    final c = _cell(a, o);
    // columns are narrower in km away from the first point's latitude: look as many columns over as needed
    final sx = (km / (_size * _cos(a) / _cos0!)).ceil();
    for (var dx = -sx; dx <= sx; dx++) {
      for (var dy = -1; dy <= 1; dy++) {
        for (final p in _cells[_key(c.$1 + dx, c.$2 + dy)] ?? const <Never>[]) {
          if (hav(a, o, lat(p), lng(p)) < km) yield p;
        }
      }
    }
  }

  /// Places with exactly this name (any case), anywhere.
  List<T> named(String n) => _names[n.toLowerCase()] ?? const <Never>[];
}
