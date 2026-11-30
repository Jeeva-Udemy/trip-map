import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'net.dart';

class GeoResult {
  String name, label;
  double lat, lng;
  List<Pt> alts;
  GeoResult(this.name, this.lat, this.lng, this.label, [List<Pt>? alts]) : alts = alts ?? [];
  Map<String, dynamic> toJson() =>
      {'name': name, 'lat': lat, 'lng': lng, 'label': label, if (alts.isNotEmpty) 'alts': alts.map((a) => a.toJson()).toList()};
  static GeoResult fromJson(dynamic v) {
    final j = asMap(v);
    return GeoResult(toS(j['name']), toD(j['lat']), toD(j['lng']), toS(j['label']),
        asList(j['alts']).map(Pt.fromJson).whereType<Pt>().toList());
  }
}

class _Cand {
  String name, label;
  double lat, lng;
  int cls; // 3 = town/city/area, 2 = landmark or district, 1 = street/address
  _Cand(this.name, this.lat, this.lng, this.cls, this.label);
}

/// Place search: TomTom → Nominatim → Photon, towns first, nearest to the bias.
class Geo {
  /// country of the user so "Salem" means Salem, Tamil Nadu for someone in India
  static String userCC() {
    try {
      final tz = DateTime.now().timeZoneName;
      final off = DateTime.now().timeZoneOffset;
      if (tz.contains('IST') || (off.inMinutes == 330)) return 'IN';
    } catch (_) {}
    return '';
  }

  static Map<String, dynamic> _gc = {};
  static bool _gcLoaded = false;
  static Map<String, dynamic> get gc {
    if (!_gcLoaded) {
      _gc = asMap(Store.ls('gc2'));
      _gcLoaded = true;
    }
    return _gc;
  }

  /// places the user picked from "Not the right place?" or from the suggestions list
  static final Map<String, GeoResult> fg = {};

  /// typed town name -> "Town, State"
  static final Map<String, String> gzq = {};

  static Future<List<_Cand>> _cands(String q, Pt? bias, String cc) async {
    final tasks = <Future<List<_Cand>> Function()>[];
    if (Net.ttOn()) {
      tasks.add(() async {
        try {
          final b = bias != null ? '&lat=${bias.lat.toStringAsFixed(4)}&lon=${bias.lng.toStringAsFixed(4)}' : '';
          final j = asMap(await Net.getJson(
              '${Net.ttBase()}search/2/geocode/${Uri.encodeComponent(q)}.json?limit=8&language=en-GB$b${cc.isNotEmpty ? '&countrySet=$cc' : ''}&${Net.ttQ()}',
              ms: 12000));
          return asList(j['results']).map((rv) {
            final r = asMap(rv), a = asMap(r['address']);
            final geo = r['type'] == 'Geography';
            final poi = asMap(r['poi']);
            String name = geo
                ? [a['municipality'], a['municipalitySubdivision'], a['countrySecondarySubdivision'], a['countrySubdivision'], q]
                    .map(toS)
                    .firstWhere((s) => s.isNotEmpty)
                : [poi['name'], a['streetName'], a['municipality'], q].map(toS).firstWhere((s) => s.isNotEmpty);
            final pos = asMap(r['position']);
            final cls = geo
                ? (RegExp('Municipality|Neighbourhood|CountryTertiary').hasMatch(toS(r['entityType'])) ? 3 : 2)
                : r['type'] == 'POI'
                    ? 2
                    : 1;
            return _Cand(name, toD(pos['lat']), toD(pos['lon']), cls, toS(a['freeformAddress']));
          }).toList();
        } catch (e) {
          Net.ttFail(e);
          return <_Cand>[];
        }
      });
    }
    tasks.add(() async {
      try {
        final a = asList(await Net.getJson(
            'https://nominatim.openstreetmap.org/search?format=jsonv2&limit=8${cc.isNotEmpty ? '&countrycodes=${cc.toLowerCase()}' : ''}&q=${Uri.encodeComponent(q)}',
            ms: 15000,
            headers: {'User-Agent': 'TourGuideFlutter/1.0'}));
        return a.map((xv) {
          final x = asMap(xv);
          final c = toS(x['category'] ?? x['class']), t = toS(x['type']);
          final dn = toS(x['display_name']);
          return _Cand(
              toS(x['name']).isNotEmpty ? toS(x['name']) : dn.split(',').first,
              toD(x['lat']),
              toD(x['lon']),
              (c == 'place' &&
                          RegExp('city|town|village|hamlet|suburb|municipality|locality|quarter|neighbourhood')
                              .hasMatch(t)) ||
                      c == 'boundary'
                  ? 3
                  : c == 'highway'
                      ? 1
                      : 2,
              dn.split(',').take(3).join(','));
        }).toList();
      } catch (_) {
        return <_Cand>[];
      }
    });
    tasks.add(() async {
      try {
        final j = asMap(await Net.getJson(
            'https://photon.komoot.io/api/?limit=8${bias != null ? '&lat=${bias.lat.toStringAsFixed(4)}&lon=${bias.lng.toStringAsFixed(4)}' : ''}&q=${Uri.encodeComponent(q)}',
            ms: 15000));
        return asList(j['features']).map(asMap).where((f) {
          final cc2 = toS(asMap(f['properties'])['countrycode']).toUpperCase();
          return cc.isEmpty || cc2.isEmpty || cc2 == cc;
        }).map((f) {
          final pr = asMap(f['properties']);
          final co = asList(asMap(f['geometry'])['coordinates']);
          return _Cand(
              toS(pr['name']).isNotEmpty ? toS(pr['name']) : q,
              toD(co[1]),
              toD(co[0]),
              pr['osm_key'] == 'place'
                  ? 3
                  : pr['osm_key'] == 'highway'
                      ? 1
                      : 2,
              [pr['name'], pr['city'], pr['state']].map(toS).where((s) => s.isNotEmpty).join(', '));
        }).toList();
      } catch (_) {
        return <_Cand>[];
      }
    });
    for (final t in tasks) {
      final c = await t();
      if (c.isNotEmpty) return c;
    }
    return [];
  }

  static GeoResult? _pickNear(List<_Cand> c, Pt? bias, String q) {
    if (c.isEmpty) return null;
    final top = c.map((x) => x.cls).reduce((a, b) => a > b ? a : b);
    final g = c.where((x) => x.cls == top).toList();
    final ql = q.toLowerCase().split(',').first.trim();
    final e = g.where((x) => x.name.toLowerCase().trim() == ql).toList();
    _Cand best;
    if (e.length > 1 && bias != null) {
      e.sort((x, y) =>
          hav(bias.lat, bias.lng, x.lat, x.lng).compareTo(hav(bias.lat, bias.lng, y.lat, y.lng)));
      best = e.first;
    } else {
      best = e.length == 1 ? e.first : g.first;
    }
    final alts = <Pt>[];
    for (final x in c) {
      if (identical(x, best) ||
          x.cls < 2 ||
          hav(x.lat, x.lng, best.lat, best.lng) < 25 ||
          alts.any((a) => hav(a.lat, a.lng, x.lat, x.lng) < 25)) {
        continue;
      }
      alts.add(Pt(x.name, x.lat, x.lng, x.label.isNotEmpty ? x.label : x.name));
    }
    return GeoResult(best.name, best.lat, best.lng, best.label.isNotEmpty ? best.label : best.name, alts.take(3).toList());
  }

  /// bias: the destination (when finding the start) or your live location
  static Future<GeoResult> geocode(String q0, Pt? bias, Pt? gps) async {
    var q = q0;
    final f = fg[q.toLowerCase().trim()];
    if (f != null) return f;
    final gz = gzq[q.toLowerCase().trim()];
    if (gz != null) q = gz;
    bias ??= gps;
    final cc = userCC();
    final k = 'v4|${q.toLowerCase()}|$cc|${bias != null ? '${bias.lat.round()},${bias.lng.round()}' : ''}';
    GeoResult keep(GeoResult r) {
      gc[k] = r.toJson();
      Store.lsSet('gc2', gc);
      return r;
    }

    if (!Net.online) {
      if (gc[k] != null) return GeoResult.fromJson(gc[k]);
      throw 'You are offline and “$q” has not been searched before.';
    }
    try {
      var c = await _cands(q, bias, cc);
      if (c.isEmpty && cc.isNotEmpty) c = await _cands(q, bias, '');
      final r = _pickNear(c, bias, q);
      if (r == null) throw 'Could not find “$q”. Check the spelling, or add the state (e.g. “$q, Tamil Nadu”).';
      return keep(r);
    } catch (e) {
      if (gc[k] != null) return GeoResult.fromJson(gc[k]);
      if (e is String) rethrow;
      throw 'Could not reach the place-search service for “$q”. Check your connection and try again.';
    }
  }

  static String farNote(Pt? s, Pt? d) {
    if (s == null || d == null) return '';
    final km = hav(s.lat, s.lng, d.lat, d.lng);
    return km > 2500
        ? 'Start “${s.name}” was found ${km.round()} km away — if that is wrong, add the state to the start (e.g. “${s.name}, Tamil Nadu”). '
        : '';
  }
}
