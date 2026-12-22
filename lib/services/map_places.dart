import '../core/models.dart';
import '../core/util.dart';
import 'backend.dart';
import 'map_extras.dart';
import 'net.dart';
import 'places.dart';

/// A shop, office, clinic, house or other building added by users (checked by an admin) or by an admin.
class MapPlace {
  final String id, n, cat, addr, phone, web;
  final double a, o;
  const MapPlace(this.id, this.n, this.cat, this.addr, this.phone, this.web, this.a, this.o);

  static MapPlace fromJson(Map<String, dynamic> j) => MapPlace(toS(j['id']), toS(j['name']), toS(j['category']),
      toS(j['address']), toS(j['phone']), toS(j['website']), toD(j['lat']), toD(j['lng']));

  LL get ll => LL(a, o);

  /// The line under the name: category and address.
  String get sub => [cat, addr].where((s) => s.isNotEmpty).join(' · ');
}

/// The shops / buildings added in the app: drawn on the map when zoomed in (like Google Maps' place pins) and
/// found in the search. Loaded for the area on screen, ~2 km squares, kept for 10 minutes.
class MapPlaces {
  static final i = MapPlaces._();
  MapPlaces._();

  /// Shops / buildings are shown from this zoom level (a part of a town); hidden when zoomed further out.
  static const minZoom = 13.0;

  /// Tourist spots added in the app (suggestions an admin approved, and admin-added places) are shown with their
  /// names from this zoom level (a district), within [touristKm] of the middle of the map.
  static const touristZoom = 10.0, touristKm = 40.0;
  String _tShown = '';

  final Map<String, (int, List<MapPlace>)> _cells = {};
  final Map<String, MapPlace> byId = {};
  String _shown = '';

  static String _cell(double a, double o) => '${(a / .02).floor()},${(o / .02).floor()}';

  /// A place was added or changed: load the areas again (the markers update at the next camera stop).
  void refresh() {
    _cells.clear();
    _shown = '';
    _tShown = '';
  }

  /// The tourist spots added in the app, with their names, around [c].
  Future<void> _tourist(LL c, double zoom, bool Function(double a, double o)? inTrip) async {
    if (zoom < touristZoom) {
      if (_tShown.isNotEmpty) {
        _tShown = '';
        MapExtras.i.clear('cp');
      }
      return;
    }
    final l = await Places.community(); // kept on the phone, fetched again every 10 minutes
    final pts = <XPt>[];
    for (final p in l) {
      final a = toD(p['lat']), o = toD(p['lng']);
      if (hav(c.a, c.o, a, o) > touristKm || (inTrip?.call(a, o) ?? false)) continue;
      final cat = toS(p['category']);
      pts.add(XPt(LL(a, o), cat.isNotEmpty ? cat.substring(0, 1).toUpperCase() : 'P', '#2e7d32',
          label: toS(p['name']), kind: 'cp:${toS(p['id'])}'));
    }
    final sig = pts.map((x) => x.kind).join(',');
    if (sig == _tShown) return;
    _tShown = sig;
    MapExtras.i.set('cp', pts);
  }

  /// The camera stopped at [c] / [zoom]: show the places around it (or hide them when zoomed out).
  /// [inTrip]: places of the open trip (they have their own numbered markers): not drawn twice.
  Future<void> around(LL c, double zoom, {bool Function(double a, double o)? inTrip}) async {
    _tourist(c, zoom, inTrip);
    if (zoom < minZoom) {
      if (_shown.isNotEmpty) {
        _shown = '';
        MapExtras.i.clear('mp');
      }
      return;
    }
    final k = _cell(c.a, c.o);
    var hit = _cells[k];
    if ((hit == null || nowMs() - hit.$1 > 600000) && Net.online && Backend.on) {
      try {
        final j = await Backend.getAction(
            'action=mapPlaces&lat=${c.a.toStringAsFixed(5)}&lng=${c.o.toStringAsFixed(5)}&r=3000',
            ms: 10000);
        if (j['ok'] == true) {
          final l = asList(j['places']).map(asMap).map(MapPlace.fromJson).toList();
          for (final p in l) {
            byId[p.id] = p;
          }
          if (_cells.length > 60) _cells.clear();
          _cells[k] = hit = (nowMs(), l);
        }
      } catch (_) {}
    }
    final l = hit?.$2 ?? const <MapPlace>[];
    final sig = '$k:${l.length}';
    if (sig == _shown) return;
    _shown = sig;
    MapExtras.i.set('mp', [
      for (final p in l) XPt(p.ll, _letter(p.cat), '#0b7a75', label: p.n, kind: 'mp:${p.id}'),
    ]);
  }

  /// A letter for the marker by kind of place.
  static String _letter(String c) {
    final s = c.toLowerCase();
    if (s.contains('pharmacy') || s.contains('medical')) return 'M';
    if (s.contains('hospital') || s.contains('clinic')) return 'H';
    if (s.contains('food') || s.contains('restaurant')) return 'F';
    if (s.contains('hotel') || s.contains('lodge')) return 'L';
    if (s.contains('school') || s.contains('college')) return 'E';
    if (s.contains('bank') || s.contains('atm')) return 'B';
    if (s.contains('petrol')) return 'P';
    if (s.contains('office')) return 'O';
    if (s.contains('house') || s.contains('apartment') || s.contains('building')) return 'A';
    if (s.contains('worship')) return 'W';
    if (s.contains('workshop') || s.contains('service')) return 'W';
    return 'S';
  }

  /// Shops / buildings whose name contains [q], nearest to [b] first (for the search box).
  static Future<List<MapPlace>> byName(String q, Pt? b) async {
    if (!Net.online || !Backend.on || q.trim().length < 3) return [];
    final at = b ?? Pt('', 13.0827, 80.2707); // no location: around Chennai (the app's start)
    try {
      final j = await Backend.getAction(
          'action=mapPlaces&q=${Uri.encodeQueryComponent(q.trim())}&lat=${at.lat.toStringAsFixed(4)}&lng=${at.lng.toStringAsFixed(4)}',
          ms: 6000);
      final l = asList(j['places']).map(asMap).map(MapPlace.fromJson).toList();
      for (final p in l) {
        i.byId[p.id] = p;
      }
      return l;
    } catch (_) {
      return [];
    }
  }
}
