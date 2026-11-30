import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:maplibre_gl/maplibre_gl.dart';

import 'config.dart';

class RouteResult {
  final Map<String, dynamic> geometry; // GeoJSON LineString
  final double distanceKm;
  final double durationMin;
  RouteResult(this.geometry, this.distanceKm, this.durationMin);
}

/// Road route between two points using the free OSRM server.
Future<RouteResult> fetchRoute(LatLng from, LatLng to) async {
  final url = Uri.parse(
    '${AppConfig.osrmBase}/${from.longitude},${from.latitude};'
    '${to.longitude},${to.latitude}?overview=full&geometries=geojson',
  );
  final res = await http.get(url);
  if (res.statusCode != 200) {
    throw Exception('Routing failed (${res.statusCode})');
  }
  final body = jsonDecode(res.body) as Map<String, dynamic>;
  final routes = body['routes'] as List?;
  if (routes == null || routes.isEmpty) throw Exception('No road route found');
  final r = routes.first as Map<String, dynamic>;
  return RouteResult(
    Map<String, dynamic>.from(r['geometry'] as Map),
    (r['distance'] as num) / 1000,
    (r['duration'] as num) / 60,
  );
}
