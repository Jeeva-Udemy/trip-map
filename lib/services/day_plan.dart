import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'net.dart';

/// Arrive / leave time of one place in the day plan (minutes after midnight) and what to watch out for.
class Slot {
  final int arrive, leave;
  final String warn; // e.g. "Closed on Mondays", "Opens 9:00", "Best at sunset (6:05 pm)"
  final bool bad; // the warning means the visit won't work as planned
  const Slot(this.arrive, this.leave, [this.warn = '', this.bad = false]);
}

/// Time-aware day plan settings and sunrise / sunset.
class DayPlan {
  /// When each day starts (minutes after midnight), 8:00 by default.
  static int get startMin => toI(Store.ls('dayStart') ?? 480);
  static set startMin(int v) => Store.lsSet('dayStart', v == 480 ? null : v);

  /// When sightseeing ends each day (minutes after midnight), 7:30 pm by default: places that would end later
  /// don't fit in the day.
  static int get endMin => toI(Store.ls('dayEnd') ?? 1170);
  static set endMin(int v) => Store.lsSet('dayEnd', v == 1170 ? null : v);

  /// "9:05 am"
  static String clock(int m) {
    final h = (m ~/ 60) % 24, mm = m % 60;
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12:${two(mm)} ${h < 12 ? 'am' : 'pm'}';
  }

  /// Sunrise and sunset for [d] at a place, in the phone's local time (minutes after midnight).
  /// NOAA's simple solar formula — a minute or two off, which is fine for planning.
  static (int, int)? sun(DateTime d, double lat, double lng) {
    final n = d.difference(DateTime(d.year, 1, 1)).inDays + 1;
    final g = 2 * math.pi / 365 * (n - 1);
    final eq = 229.18 *
        (0.000075 + 0.001868 * math.cos(g) - 0.032077 * math.sin(g) - 0.014615 * math.cos(2 * g) - 0.040849 * math.sin(2 * g));
    final decl = 0.006918 -
        0.399912 * math.cos(g) +
        0.070257 * math.sin(g) -
        0.006758 * math.cos(2 * g) +
        0.000907 * math.sin(2 * g) -
        0.002697 * math.cos(3 * g) +
        0.00148 * math.sin(3 * g);
    final la = lat * math.pi / 180;
    final c = math.cos(90.833 * math.pi / 180) / (math.cos(la) * math.cos(decl)) - math.tan(la) * math.tan(decl);
    if (c.abs() > 1) return null; // polar day / night
    final ha = math.acos(c) * 180 / math.pi;
    final off = DateTime(d.year, d.month, d.day, 12).timeZoneOffset.inMinutes;
    final rise = (720 - 4 * (lng + ha) - eq + off).round();
    final set = (720 - 4 * (lng - ha) - eq + off).round();
    return (rise, set);
  }

  /// Places best seen early (sunrise points, morning-only) go first in a day, sunset / night ones last.
  static int todRank(Place p) {
    final t = p.tod.split(',').where((x) => x.isNotEmpty).toSet();
    if (t.isEmpty) return 1;
    if (t.every((x) => x == 'morning')) return 0;
    if (t.every((x) => x == 'evening' || x == 'night')) return 2;
    return 1;
  }

  static final _outdoor =
      RegExp('park|garden|falls|waterfall|beach|lake|view|peak|point|trek|hill|dam|boat|zoo|safari|forest|reserve|island|valley|meadow|fort');
  static bool outdoor(Place p) => _outdoor.hasMatch('${p.t} ${p.n}'.toLowerCase());
}

/// One day's forecast.
class DayWeather {
  final int code, rain; // WMO weather code, chance of rain (%)
  final double tmax, tmin;
  const DayWeather(this.code, this.tmax, this.tmin, this.rain);

  String get icon => code == 0
      ? '☀️'
      : code <= 2
          ? '🌤️'
          : code == 3
              ? '☁️'
              : code <= 48
                  ? '🌫️'
                  : code <= 67 || (code >= 80 && code <= 82)
                      ? '🌧️'
                      : code <= 77 || code == 85 || code == 86
                          ? '🌨️'
                          : '⛈️';

  bool get wet => rain >= 60 || (code >= 61 && code != 71 && code != 73 && code != 75 && code != 77);

  /// "🌧️ 29°/22° · 70% rain"
  String get text => '$icon ${tmax.round()}°/${tmin.round()}°${rain > 0 ? ' · $rain% rain' : ''}';
}

/// Weather for each trip day (Open-Meteo: free, no key, up to 16 days ahead).
class Weather extends ChangeNotifier {
  static final i = Weather._();
  Weather._();

  final Map<String, Map<String, DayWeather>> _byCell = {};
  final Map<String, int> _asked = {};

  static String _cell(double a, double o) => '${(a * 10).round() / 10},${(o * 10).round() / 10}';

  /// The forecast for [ymd] near a point (null when not loaded yet or too far ahead).
  DayWeather? at(double lat, double lng, String ymd) {
    final c = _cell(lat, lng);
    final m = _byCell[c];
    if (m == null) {
      _load(lat, lng, c);
      return null;
    }
    return m[ymd];
  }

  Future<void> _load(double lat, double lng, String c) async {
    if (!Net.online || nowMs() - (_asked[c] ?? 0) < 600000) return;
    _asked[c] = nowMs();
    final ck = 'wx:$c';
    final saved = asMap(Store.get('r', ck));
    if (saved.isNotEmpty && nowMs() - toI(saved['t']) < 3 * 3600000) {
      _byCell[c] = _read(asMap(saved['j']));
      notifyListeners();
      return;
    }
    try {
      final j = asMap(await Net.getJson(
          'https://api.open-meteo.com/v1/forecast?latitude=${lat.toStringAsFixed(3)}&longitude=${lng.toStringAsFixed(3)}'
          '&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max&timezone=auto&forecast_days=16',
          ms: 15000));
      _byCell[c] = _read(j);
      Store.put('r', ck, {'t': nowMs(), 'j': j});
      notifyListeners();
    } catch (_) {
      if (saved.isNotEmpty) {
        _byCell[c] = _read(asMap(saved['j']));
        notifyListeners();
      }
    }
  }

  static Map<String, DayWeather> _read(Map<String, dynamic> j) {
    final d = asMap(j['daily']);
    final t = asList(d['time']);
    final wc = asList(d['weather_code']), mx = asList(d['temperature_2m_max']), mn = asList(d['temperature_2m_min']);
    final pr = asList(d['precipitation_probability_max']);
    return {
      for (var k = 0; k < t.length; k++)
        toS(t[k]): DayWeather(k < wc.length ? toI(wc[k]) : 0, k < mx.length ? toD(mx[k]) : 0, k < mn.length ? toD(mn[k]) : 0,
            k < pr.length ? toI(pr[k]) : 0),
    };
  }
}
