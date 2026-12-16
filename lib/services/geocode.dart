import 'dart:math' as math;

import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'net.dart';
import 'picks.dart';
import 'place_files.dart';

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
  double conf; // how sure the service is (0..1)
  _Cand(this.name, this.lat, this.lng, this.cls, this.label, [this.conf = .5]);
}

/// Place search, like Google Maps: TomTom (with a key), Esri, OpenStreetMap (Nominatim) and Photon are asked
/// together — nearby first — and the results are ranked by how well the name matches and how close they are
/// to you (or to the destination, when finding the start).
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

  /// The last search found nothing that really matches the name and showed the nearest town instead.
  static String lastApprox = '';

  static const _esri = 'https://geocode.arcgis.com/arcgis/rest/services/World/GeocodeServer/findAddressCandidates';

  /// Esri world places (shops, colleges, turfs…), free without a key for searches that aren't stored.
  static Future<List<_Cand>> esri(String q, Pt? bias, String cc, {int max = 8}) async {
    final c3 = cc == 'IN' ? 'IND' : '';
    final base = '$_esri?f=json&SingleLine=${Uri.encodeComponent(q)}&maxLocations=$max'
        '&outFields=PlaceName,Type,Place_addr,Addr_type,City,Region${c3.isNotEmpty ? '&countryCode=$c3' : ''}&langCode=EN';
    List<_Cand> parse(dynamic j) => asList(asMap(j)['candidates']).map(asMap).map((c) {
          final at = asMap(c['attributes']), loc = asMap(c['location']);
          final ty = toS(at['Addr_type']);
          final nm = toS(at['PlaceName']).isNotEmpty ? toS(at['PlaceName']) : toS(c['address']).split(',').first;
          final cls = ty == 'Locality' ? 3 : (ty == 'POI' ? 2 : 1);
          return _Cand(nm, toD(loc['y']), toD(loc['x']), cls,
              toS(at['Place_addr']).isNotEmpty ? toS(at['Place_addr']) : toS(c['address']), toD(c['score']) / 100);
        }).where((c) => isFin(c.lat) && c.conf >= .75).toList();
    var out = <_Cand>[];
    if (bias != null) {
      // nearby first (about 60 km around)
      const d = .6;
      final ext = '${(bias.lng - d).toStringAsFixed(3)},${(bias.lat - d).toStringAsFixed(3)},'
          '${(bias.lng + d).toStringAsFixed(3)},${(bias.lat + d).toStringAsFixed(3)}';
      out = parse(await Net.getJson('$base&searchExtent=$ext', ms: 12000));
    }
    if (out.length < 2) {
      final b = bias != null ? '&location=${bias.lng.toStringAsFixed(4)},${bias.lat.toStringAsFixed(4)}' : '';
      out = [...out, ...parse(await Net.getJson('$base$b', ms: 12000))];
    }
    return out;
  }

  /// The address of a point on the map (TomTom, else OpenStreetMap) and its town; null when none is found.
  static Future<({String address, String town})?> reverse(double lat, double lng) async {
    if (!Net.online) return null;
    final la = lat.toStringAsFixed(6), lo = lng.toStringAsFixed(6);
    String first(Map<String, dynamic> a, List<String> ks) =>
        ks.map((k) => toS(a[k]).trim()).firstWhere((s) => s.isNotEmpty, orElse: () => '');
    if (Net.ttOn()) {
      try {
        final j = asMap(await Net.getJson('${Net.ttBase()}search/2/reverseGeocode/$la,$lo.json?language=en-GB&${Net.ttQ()}', ms: 6000));
        final l = asList(j['addresses']);
        final a = l.isEmpty ? <String, dynamic>{} : asMap(asMap(l.first)['address']);
        final t = toS(a['freeformAddress']).trim();
        if (t.isNotEmpty) {
          final st = toS(a['countrySubdivisionName']).isNotEmpty ? toS(a['countrySubdivisionName']) : toS(a['countrySubdivision']);
          final full = st.isEmpty || t.toLowerCase().contains(st.toLowerCase()) ? t : '$t, $st';
          return (address: full, town: first(a, ['municipality', 'countrySecondarySubdivision']));
        }
      } catch (e) {
        Net.ttFail(e);
      }
    }
    try {
      final j = asMap(await Net.getJson(
          'https://nominatim.openstreetmap.org/reverse?format=jsonv2&zoom=18&addressdetails=1&accept-language=en&lat=$la&lon=$lo',
          ms: 6000,
          headers: const {'User-Agent': 'TourGuideFlutter/1.0'}));
      final t = toS(j['display_name']).replaceFirst(RegExp(r', India$'), '').trim();
      if (t.isEmpty) return null;
      return (address: t, town: first(asMap(j['address']), ['city', 'town', 'village', 'municipality', 'county']));
    } catch (_) {
      return null;
    }
  }

  /// Suggestions while typing: (name, area, lat, lng) from Esri.
  static Future<List<(String, String, double, double)>> esriAc(String q, Pt? bias, String cc) async {
    final l = await esri(q, bias, cc, max: 6);
    return l.map((c) {
      final parts = c.label.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty && s != c.name).toList();
      final area = parts.length > 2 ? parts.sublist(parts.length - 3, parts.length - 1).join(', ') : parts.join(', ');
      return (c.name, area, c.lat, c.lng);
    }).toList();
  }

  static Future<List<_Cand>> _filePlaces(String q, Pt bias) async => (await PlaceFiles.search(q, bias.lat, bias.lng, limit: 8))
      .map((h) => _Cand(h.p.n, h.p.a, h.p.o, h.p.c == 'town' ? 3 : 2, h.label, .85))
      .toList();

  static Future<List<_Cand>> _cands(String q, Pt? bias, String cc) async {
    final tasks = <Future<List<_Cand>>>[];
    Future<List<_Cand>> safe(Future<List<_Cand>> Function() f) async {
      try {
        return await f();
      } catch (_) {
        return <_Cand>[];
      }
    }

    if (Net.ttOn()) {
      tasks.add(() async {
        try {
          final b = bias != null ? '&lat=${bias.lat.toStringAsFixed(4)}&lon=${bias.lng.toStringAsFixed(4)}' : '';
          final j = asMap(await Net.getJson(
              '${Net.ttBase()}search/2/search/${Uri.encodeComponent(q)}.json?limit=8&idxSet=Geo,POI,PAD,Addr&language=en-GB$b${cc.isNotEmpty ? '&countrySet=$cc' : ''}&${Net.ttQ()}',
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
            return _Cand(name, toD(pos['lat']), toD(pos['lon']), cls, toS(a['freeformAddress']), .8);
          }).toList();
        } catch (e) {
          Net.ttFail(e);
          return <_Cand>[];
        }
      }());
    }
    // the offline place files (Overture: shops, colleges, grounds…) and what other people picked for these words
    if (bias != null) tasks.add(safe(() => _filePlaces(q, bias)));
    tasks.add(safe(() async => (await Picks.find(q, bias)).map((p) => _Cand(p.$1, p.$3, p.$4, 2, p.$2, .95)).toList()));
    tasks.add(safe(() => esri(q, bias, cc)));
    // OpenStreetMap: around you first (Nominatim asks for one request at a time, so these two run in turn)
    tasks.add(safe(() async {
      List<_Cand> parse(dynamic a0) => asList(a0).map((xv) {
            final x = asMap(xv);
            final c = toS(x['category'] ?? x['class']), t = toS(x['type']);
            final dn = toS(x['display_name']);
            return _Cand(
                toS(x['name']).isNotEmpty ? toS(x['name']) : dn.split(',').first,
                toD(x['lat']),
                toD(x['lon']),
                (c == 'place' && RegExp('city|town|village|hamlet|suburb|municipality|locality|quarter|neighbourhood').hasMatch(t)) ||
                        c == 'boundary'
                    ? 3
                    : c == 'highway'
                        ? 1
                        : 2,
                dn.split(',').take(3).join(','),
                .6);
          }).toList();
      const h = {'User-Agent': 'TourGuideFlutter/1.0'};
      final ccp = cc.isNotEmpty ? '&countrycodes=${cc.toLowerCase()}' : '';
      var out = <_Cand>[];
      if (bias != null) {
        const d = .6;
        final vb = '${(bias.lng - d).toStringAsFixed(3)},${(bias.lat + d).toStringAsFixed(3)},'
            '${(bias.lng + d).toStringAsFixed(3)},${(bias.lat - d).toStringAsFixed(3)}';
        out = parse(await Net.getJson(
            'https://nominatim.openstreetmap.org/search?format=jsonv2&limit=8$ccp&viewbox=$vb&bounded=1&q=${Uri.encodeComponent(q)}',
            ms: 12000,
            headers: h));
      }
      if (out.length < 2) {
        out = [
          ...out,
          ...parse(await Net.getJson('https://nominatim.openstreetmap.org/search?format=jsonv2&limit=8$ccp&q=${Uri.encodeComponent(q)}',
              ms: 12000, headers: h))
        ];
      }
      return out;
    }));
    tasks.add(safe(() async {
      final j = asMap(await Net.getJson(
          'https://photon.komoot.io/api/?limit=8${bias != null ? '&lat=${bias.lat.toStringAsFixed(4)}&lon=${bias.lng.toStringAsFixed(4)}&zoom=12&location_bias_scale=0.3' : ''}&q=${Uri.encodeComponent(q)}',
          ms: 12000));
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
            [pr['name'], pr['street'], pr['city'] ?? pr['county'], pr['state']].map(toS).where((s) => s.isNotEmpty).join(', '),
            .5);
      }).toList();
    }));
    final res = await Future.wait(tasks);
    // merge, dropping the same place found by two services
    final out = <_Cand>[];
    for (final l in res) {
      for (final c in l) {
        if (!isFin(c.lat) || !isFin(c.lng)) continue;
        final dup = out.indexWhere((x) => hav(x.lat, x.lng, c.lat, c.lng) < .3 && _nameSim(_toks(x.name), c.name) > .6);
        if (dup >= 0) {
          out[dup].conf = math.max(out[dup].conf, c.conf) + .05; // found twice: more likely right
        } else {
          out.add(c);
        }
      }
    }
    return out;
  }

  static const _skip = {'the', 'of', 'and', 'in', 'near', 'at', 'a', 'an'};
  static String _n(String w) {
    final x = w.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    return const {'govt': 'government', 'gov': 'government', 'clg': 'college', 'hosp': 'hospital', 'rd': 'road', 'st': 'street'}[x] ?? x;
  }

  static List<String> _toks(String s) =>
      s.replaceAll('&', ' and ').split(RegExp(r'[\s,./()-]+')).map(_n).where((w) => w.isNotEmpty && !_skip.contains(w)).toList();

  /// Share of the query words found in [text] (0..1); close spellings count (turf / turff).
  static double _nameSim(List<String> qt, String text) {
    if (qt.isEmpty) return 0;
    final tt = _toks(text);
    var hit = 0.0;
    for (final w in qt) {
      if (tt.contains(w)) {
        hit += 1;
      } else if (tt.any((t) => (t.length > 3 && w.length > 3 && (t.startsWith(w) || w.startsWith(t))) || (w.length > 4 && osa(w, t, 1) <= 1))) {
        hit += .8;
      }
    }
    return hit / qt.length;
  }

  static GeoResult? _pickNear(List<_Cand> c, Pt? bias, String q) {
    lastApprox = '';
    if (c.isEmpty) return null;
    final qt = _toks(q);
    double nameOf(_Cand x) => math.max(_nameSim(qt, x.name), _nameSim(qt, '${x.name} ${x.label}') * .95);
    double score(_Cand x) {
      final nm = nameOf(x);
      final prox = bias == null ? .5 : math.exp(-hav(bias.lat, bias.lng, x.lat, x.lng) / 40);
      // the name decides first (cubed: a full match beats a near one), then how close it is
      var s = nm * nm * nm * .7 + prox * .3 + x.conf * .05;
      // a town typed by its exact name ("Salem")
      if (x.cls == 3 && _toks(x.name).join(' ') == qt.join(' ')) s += .2;
      if (x.cls == 1) s -= .05; // a bare street / address
      return s;
    }

    final sc = {for (final x in c) x: score(x)};
    final sorted = [...c]..sort((x, y) => sc[y]!.compareTo(sc[x]!));
    final best = sorted.first;
    if (nameOf(best) < .5) lastApprox = best.name; // nothing really matches: showing the closest town / area
    final alts = <Pt>[];
    for (final x in sorted.skip(1)) {
      if (nameOf(x) < .5 ||
          hav(x.lat, x.lng, best.lat, best.lng) < 1 ||
          alts.any((a) => hav(a.lat, a.lng, x.lat, x.lng) < 1)) {
        continue;
      }
      alts.add(Pt(x.name, x.lat, x.lng, x.label.isNotEmpty ? x.label : x.name));
    }
    return GeoResult(best.name, best.lat, best.lng, best.label.isNotEmpty ? best.label : best.name, alts.take(4).toList());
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
    final k = 'v5|${q.toLowerCase()}|$cc|${bias != null ? '${bias.lat.round()},${bias.lng.round()}' : ''}';
    GeoResult keep(GeoResult r) {
      gc[k] = r.toJson();
      Store.lsSet('gc2', gc);
      return r;
    }

    if (!Net.online) {
      if (gc[k] != null) return GeoResult.fromJson(gc[k]);
      // offline: the place files already on the phone
      if (bias != null) {
        try {
          final r = _pickNear(await _filePlaces(q, bias), bias, q);
          if (r != null && lastApprox.isEmpty) return r;
        } catch (_) {}
      }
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
      if (e is String || e is AppErr) rethrow;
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
