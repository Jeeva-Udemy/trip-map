import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'net.dart';
import 'places.dart';

/// Opening hours of one place, by weekday (0 = Monday … 6 = Sunday).
/// Each day: a list of (open, close) in minutes after midnight; an empty list = closed that day;
/// null = not known for that day.
class Hours {
  final List<List<(int, int)>?> days;
  final String raw;
  Hours(this.days, this.raw);

  bool closedOn(DateTime d) => days[d.weekday - 1] != null && days[d.weekday - 1]!.isEmpty;
  List<(int, int)>? on(DateTime d) => days[d.weekday - 1];

  static String hhmm(int m) => '${(m ~/ 60) % 24}:${two(m % 60)}';

  /// "9:00–17:00" / "Closed" / "" (not known).
  String text(DateTime d) {
    final l = on(d);
    if (l == null) return '';
    if (l.isEmpty) return 'Closed';
    if (l.length == 1 && l.first.$1 == 0 && l.first.$2 >= 1440) return 'Open 24 hours';
    return l.map((x) => '${hhmm(x.$1)}–${hhmm(x.$2)}').join(', ');
  }

  // ---------------------------------------------------------------- OpenStreetMap opening_hours
  static const _wd = ['mo', 'tu', 'we', 'th', 'fr', 'sa', 'su'];
  static const _mon = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

  /// Reads the common forms of OpenStreetMap's opening_hours: "Mo-Fr 09:00-17:00; Sa 10:00-14:00; Su off",
  /// "Tu-Su 09:30-17:30", "24/7", "06:00-12:00,16:00-20:30", "Mo-Su sunrise-sunset". Rules for months,
  /// holidays (PH / SH) and weeks are skipped. Returns null when nothing could be read.
  static Hours? parse(String s0) {
    final s = s0.trim().toLowerCase();
    if (s.isEmpty) return null;
    final days = List<List<(int, int)>?>.filled(7, null);
    if (s == '24/7') return Hours(List.filled(7, [(0, 1440)]), s0);
    var any = false, allDays = false, skipped = false;
    for (var rule in s.split(RegExp(r'\s*[;|]\s*'))) {
      rule = rule.replaceAll('"', '').trim();
      if (rule.isEmpty) continue;
      if (rule.startsWith('ph') || rule.startsWith('sh') || rule.contains('week') || _mon.any((m) => rule.startsWith(m))) {
        skipped = rule.startsWith(RegExp('[a-z]{3}')) && !rule.startsWith('ph') && !rule.startsWith('sh');
        continue;
      }
      // weekdays first ("mo-fr,su"), then the times ("09:00-13:00,14:00-18:00" / "off")
      final m = RegExp(r'^((?:(?:mo|tu|we|th|fr|sa|su)(?![a-z])(?:\s*-\s*(?:mo|tu|we|th|fr|sa|su)(?![a-z]))?\s*,?\s*)+)?(.*)$')
          .firstMatch(rule);
      if (m == null) continue;
      final dsel = (m.group(1) ?? '').replaceAll(' ', '');
      var times = (m.group(2) ?? '').trim();
      times = times.replaceAll(RegExp(r',?\s*ph\s*(off)?'), '').trim();
      final sel = <int>{};
      if (dsel.isEmpty) {
        allDays = true;
        sel.addAll([0, 1, 2, 3, 4, 5, 6]);
      } else {
        for (final part in dsel.split(',').where((x) => x.isNotEmpty)) {
          final ab = part.split('-');
          final a = _wd.indexOf(ab[0]), b = ab.length > 1 ? _wd.indexOf(ab[1]) : a;
          if (a < 0 || b < 0) continue;
          for (var k = a;; k = (k + 1) % 7) {
            sel.add(k);
            if (k == b) break;
          }
        }
      }
      if (sel.isEmpty) continue;
      List<(int, int)>? ranges;
      if (times == 'off' || times == 'closed') {
        ranges = [];
      } else if (times.isEmpty && dsel.isNotEmpty) {
        ranges = [(0, 1440)]; // "Mo-Fr" alone: open those days, hours not given
      } else {
        ranges = [];
        for (final t in times.split(RegExp(r'\s*,\s*'))) {
          final tm = RegExp(r'^(\d{1,2}):(\d{2})\s*-\s*(\d{1,2}):(\d{2})\+?$').firstMatch(t);
          if (tm != null) {
            final a = toI(tm.group(1)) * 60 + toI(tm.group(2));
            var b = toI(tm.group(3)) * 60 + toI(tm.group(4));
            if (b <= a) b += 1440; // past midnight
            ranges.add((a, b));
          } else if (t.contains('sunrise') || t.contains('sunset')) {
            ranges.add((6 * 60, 18 * 60 + 30)); // roughly daylight
          }
        }
        if (ranges.isEmpty) continue;
      }
      for (final k in sel) {
        days[k] = ranges;
      }
      any = true;
    }
    if (!any) return null;
    // OpenStreetMap: days no rule mentions are closed ("Tu-Su 09:30-17:30" = closed on Mondays)
    if (!allDays && !skipped) {
      for (var k = 0; k < 7; k++) {
        days[k] ??= [];
      }
    }
    return Hours(days, s0);
  }
}

/// Opening hours of a trip's places, from OpenStreetMap (Overture's open data has no opening hours).
/// Fetched once per destination with one Overpass request and kept on the phone for a week.
class OpeningHours extends ChangeNotifier {
  static final i = OpeningHours._();
  OpeningHours._();

  /// place key → hours.
  final Map<String, Hours> byKey = {};
  final Set<String> _asked = {};

  Hours? of(Place p) => byKey[p.key];

  /// Looks up the opening hours of [places] around [lat]/[lng] (within [rKm]).
  Future<void> loadFor(double lat, double lng, double rKm, List<Place> places) async {
    if (places.isEmpty) return;
    final ck = 'oh2:${lat.toStringAsFixed(2)},${lng.toStringAsFixed(2)}:${rKm.round()}';
    if (_asked.contains(ck)) {
      _match(asList(asMap(Store.get('r', ck))['l']), places);
      return;
    }
    _asked.add(ck);
    var c = asMap(Store.get('r', ck));
    if (c.isEmpty || nowMs() - toI(c['t']) > 7 * 86400000) {
      if (!Net.online) {
        if (c.isNotEmpty) _match(asList(c['l']), places);
        return;
      }
      try {
        final r = (rKm.clamp(3, 45) * 1000).round();
        final q = '[out:json][timeout:25];('
            'nwr["opening_hours"]["name"]["tourism"](around:$r,$lat,$lng);'
            'nwr["opening_hours"]["name"]["historic"](around:$r,$lat,$lng);'
            'nwr["opening_hours"]["name"]["leisure"~"park|garden|nature_reserve|water_park"](around:$r,$lat,$lng);'
            'nwr["opening_hours"]["name"]["amenity"~"place_of_worship|planetarium|arts_centre"](around:$r,$lat,$lng);'
            ');out tags center 600;';
        final j = await Places.overpass(q);
        final l = <List<dynamic>>[];
        for (final e in asList(j['elements'])) {
          final m = asMap(e), t = asMap(m['tags']);
          final la = m['lat'] ?? asMap(m['center'])['lat'], lo = m['lon'] ?? asMap(m['center'])['lon'];
          if (la == null || lo == null) continue;
          l.add([toS(t['name:en']).isNotEmpty ? toS(t['name:en']) : toS(t['name']), toS(t['name']), toD(la), toD(lo), toS(t['opening_hours'])]);
        }
        c = {'t': nowMs(), 'l': l};
        Store.put('r', ck, c);
      } catch (_) {
        _asked.remove(ck); // try again later
        if (c.isEmpty) return;
      }
    }
    _match(asList(c['l']), places);
  }

  void _match(List<dynamic> l, List<Place> places) {
    var changed = false;
    for (final p in places) {
      if (byKey.containsKey(p.key)) continue;
      final pn = acNorm(p.n);
      for (final v in l) {
        final x = asList(v);
        if (x.length < 5) continue;
        if (hav(p.a, p.o, toD(x[2]), toD(x[3])) > .5) continue;
        final n1 = acNorm(toS(x[0])), n2 = acNorm(toS(x[1]));
        final same = pn == n1 || pn == n2 || (pn.length > 5 && (n1.contains(pn) || pn.contains(n1)));
        if (!same) continue;
        final h = Hours.parse(toS(x[4]));
        if (h != null) {
          byKey[p.key] = h;
          changed = true;
        }
        break;
      }
    }
    if (changed) notifyListeners();
  }
}
