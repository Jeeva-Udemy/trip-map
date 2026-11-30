import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

class Place {
  final String id, name, region, state, category;
  final double lat, lng;

  const Place({
    required this.id,
    required this.name,
    required this.region,
    required this.state,
    required this.category,
    required this.lat,
    required this.lng,
  });

  static Place fromProps(Map props, double lat, double lng) => Place(
        id: '${props['id'] ?? ''}',
        name: '${props['name'] ?? ''}',
        region: '${props['region'] ?? ''}',
        state: '${props['state'] ?? ''}',
        category: '${props['category'] ?? ''}',
        lat: lat,
        lng: lng,
      );
}

/// Loads the bundled places (exported from Tourist_Places_DB.xlsx).
class PlaceStore {
  late final Map<String, dynamic> geojson;
  late final List<Place> places;

  Future<void> load() async {
    final text = await rootBundle.loadString('assets/places.geojson');
    geojson = jsonDecode(text) as Map<String, dynamic>;
    places = [
      for (final f in geojson['features'] as List)
        Place.fromProps(
          f['properties'] as Map,
          (f['geometry']['coordinates'][1] as num).toDouble(),
          (f['geometry']['coordinates'][0] as num).toDouble(),
        ),
    ];
  }

  List<Place> search(String query, {int limit = 30}) {
    final q = query.trim().toLowerCase();
    if (q.length < 2) return const [];
    final out = <Place>[];
    for (final p in places) {
      if (p.name.toLowerCase().contains(q) ||
          p.region.toLowerCase().contains(q) ||
          p.state.toLowerCase().contains(q)) {
        out.add(p);
        if (out.length >= limit) break;
      }
    }
    return out;
  }
}
