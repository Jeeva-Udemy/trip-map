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

/// One kind of spending in Budget → Spent.
class SpendCat {
  final String id, label, emoji;
  const SpendCat(this.id, this.label, this.emoji);
}

/// Money actually spent during the trip: what for, how much, who paid, a remark. Kept in the trip.
class Spend {
  static const cats = [
    SpendCat('fuel', 'Fuel', '⛽'),
    SpendCat('breakfast', 'Breakfast', '🍳'),
    SpendCat('lunch', 'Lunch', '🍛'),
    SpendCat('dinner', 'Dinner', '🍽️'),
    SpendCat('snacks', 'Snacks', '🍿'),
    SpendCat('stay', 'Stay', '🏨'),
    SpendCat('tolls', 'Tolls', '🛣️'),
    SpendCat('fees', 'Entry fees', '🎟️'),
    SpendCat('parking', 'Parking', '🅿️'),
    SpendCat('other', 'Others', '🧾'),
  ];

  /// Food is shown as one total with breakfast / lunch / dinner / snacks under it.
  static const food = {'breakfast', 'lunch', 'dinner', 'snacks'};

  static SpendCat cat(String id) => cats.firstWhere((c) => c.id == id, orElse: () => cats.last);

  /// The trip's spending, newest first.
  static List<Map<String, dynamic>> of(Trip t) => [...t.spend]..sort((a, b) => toI(b['t']).compareTo(toI(a['t'])));

  /// The people who can pay: you first, then the names added to the trip.
  static List<String> people(Trip t) => ['Me', ...t.crew.where((n) => n != 'Me')];

  static Map<String, dynamic> make(String cat, double amt, String who, String note, int day) => {
        'id': '${nowMs().toRadixString(36)}${math.Random().nextInt(1 << 20).toRadixString(36)}',
        'cat': cat,
        'amt': amt,
        'who': who,
        if (note.isNotEmpty) 'note': note,
        't': nowMs(),
        'day': day,
      };

  /// Totals: per kind, per person, per person and kind, all.
  static ({Map<String, double> byCat, Map<String, double> byWho, Map<String, Map<String, double>> whoCat, double total})
      sums(Trip t) {
    final byCat = <String, double>{}, byWho = <String, double>{};
    final whoCat = <String, Map<String, double>>{};
    var total = 0.0;
    for (final e in t.spend) {
      final c = toS(e['cat']), w = toS(e['who']).isEmpty ? 'Me' : toS(e['who']);
      final v = toD(e['amt']);
      byCat[c] = (byCat[c] ?? 0) + v;
      byWho[w] = (byWho[w] ?? 0) + v;
      (whoCat[w] ??= {})[c] = (whoCat[w]![c] ?? 0) + v;
      total += v;
    }
    return (byCat: byCat, byWho: byWho, whoCat: whoCat, total: total);
  }

  /// Split equally among [people]: who pays whom, fewest payments (biggest debts first).
  static List<(String, String, double)> settle(Map<String, double> paid, List<String> people) {
    if (people.length < 2) return const [];
    final total = paid.values.fold<double>(0, (a, b) => a + b);
    final share = total / people.length;
    final bal = {for (final p in people) p: (paid[p] ?? 0) - share};
    for (final e in paid.entries) {
      if (!bal.containsKey(e.key)) bal[e.key] = e.value - share; // paid but no longer in the list
    }
    final owe = bal.entries.where((e) => e.value < -.5).map((e) => [e.key, -e.value]).toList()
      ..sort((a, b) => (b[1] as double).compareTo(a[1] as double));
    final get = bal.entries.where((e) => e.value > .5).map((e) => [e.key, e.value]).toList()
      ..sort((a, b) => (b[1] as double).compareTo(a[1] as double));
    final out = <(String, String, double)>[];
    var i = 0, j = 0;
    while (i < owe.length && j < get.length) {
      final x = math.min(owe[i][1] as double, get[j][1] as double);
      out.add((owe[i][0] as String, get[j][0] as String, x));
      owe[i][1] = (owe[i][1] as double) - x;
      get[j][1] = (get[j][1] as double) - x;
      if ((owe[i][1] as double) < .5) i++;
      if ((get[j][1] as double) < .5) j++;
    }
    return out;
  }
}
