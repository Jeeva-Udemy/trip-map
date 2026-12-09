import 'dart:math' as math;

import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';

/// Trip budget: fuel (km × mileage × fuel price), entry fees, tolls, food, stay — and the share per person.
/// Mileage and fuel price are entered once (kept for every trip); the rest is kept per trip.
class Budget {
  int people;
  double food; // ₹ per person per day
  double stay; // ₹ per night (whole group)
  double tolls; // ₹ for the whole trip
  double other; // ₹
  bool ret; // count the drive back home
  Budget({this.people = 2, this.food = 600, this.stay = 0, this.tolls = 0, this.other = 0, this.ret = true});

  static double get mileage => toD(Store.ls('mileage'), 15); // km per litre
  static set mileage(double v) => Store.lsSet('mileage', v);
  static double get fuelPrice => toD(Store.ls('fuelPrice'), 102); // ₹ per litre
  static set fuelPrice(double v) => Store.lsSet('fuelPrice', v);

  static Budget of(Trip t) {
    final j = asMap(Store.ls('budget:${t.id}'));
    if (j.isEmpty) return Budget();
    return Budget(
        people: math.max(1, toI(j['people'], 2)),
        food: toD(j['food'], 600),
        stay: toD(j['stay']),
        tolls: toD(j['tolls']),
        other: toD(j['other']),
        ret: j['ret'] != false);
  }

  void save(Trip t) => Store.lsSet('budget:${t.id}', {
        'people': people,
        'food': food,
        'stay': stay,
        'tolls': tolls,
        'other': other,
        'ret': ret,
      });

  /// Entry fee per person in ₹ from texts like "₹50 · kids ₹10" / "Free"; null = not known.
  static double? fee(String f) {
    final s = f.trim().toLowerCase();
    if (s.isEmpty) return null;
    if (s.startsWith('free')) return 0;
    final m = RegExp(r'(?:₹|rs\.?|inr)\s*(\d+(?:\.\d+)?)').firstMatch(s) ?? RegExp(r'^(\d+(?:\.\d+)?)').firstMatch(s);
    return m == null ? null : toD(m.group(1));
  }

  /// Everything worked out for a trip: [roadKm] = start → destination, [tourKm] = between the places.
  ({double km, double litres, double fuel, double fees, int unknownFees, double food, double stay, double total, double each})
      sum(Trip t, List<Place> places, double roadKm, double tourKm) {
    final km = roadKm * (ret ? 2 : 1) + tourKm;
    final litres = mileage > 0 ? km / mileage : 0.0;
    final fuel = litres * fuelPrice;
    var fees = 0.0, unknown = 0;
    for (final p in places) {
      final f = fee(p.fee);
      if (f == null) {
        unknown++;
      } else {
        fees += f * people;
      }
    }
    final days = t.nDays;
    final fd = food * people * days;
    final st = stay * math.max(0, days - 1);
    final total = fuel + fees + fd + st + tolls + other;
    return (
      km: km,
      litres: litres,
      fuel: fuel,
      fees: fees,
      unknownFees: unknown,
      food: fd,
      stay: st,
      total: total,
      each: total / math.max(1, people),
    );
  }

  /// "₹1,23,450" (Indian grouping).
  static String rupees(num v) {
    final s = v.round().abs().toString();
    if (s.length <= 3) return '₹${v < 0 ? '-' : ''}$s';
    final last3 = s.substring(s.length - 3);
    var rest = s.substring(0, s.length - 3);
    final parts = <String>[];
    while (rest.length > 2) {
      parts.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) parts.insert(0, rest);
    return '₹${v < 0 ? '-' : ''}${parts.join(',')},$last3';
  }
}
