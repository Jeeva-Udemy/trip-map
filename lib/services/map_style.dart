import 'dart:convert';

import '../core/config.dart';
import '../core/store.dart';
import 'net.dart';

/// Map pictures: the same tile layers as the web app (Esri, or TomTom when a key is set).
class MapStyle {
  static const _e = 'https://server.arcgisonline.com/ArcGIS/rest/services/';
  static const esri = {
    'map': ['${_e}World_Street_Map/MapServer/tile/{z}/{y}/{x}'],
    'sat': [
      '${_e}World_Imagery/MapServer/tile/{z}/{y}/{x}',
      '${_e}Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}'
    ],
    'hyb': [
      '${_e}World_Imagery/MapServer/tile/{z}/{y}/{x}',
      '${_e}Reference/World_Transportation/MapServer/tile/{z}/{y}/{x}',
      '${_e}Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}'
    ],
  };

  static String lyr() {
    final v = Store.ls('lyr')?.toString();
    return v == 'map' || v == 'hyb' || v == 'sat' ? v! : 'map'; // default: Map
  }

  static bool traffic() => Store.ls('traffic') != null;

  static List<String> tiles(String l, bool light, {bool forOffline = false}) {
    if (!forOffline && Net.ttTiles()) {
      final t = '${Net.ttBase()}map/1/tile/';
      final st = light ? 'main' : 'night';
      final q = Net.ttQ();
      return {
        'map': ['${t}basic/$st/{z}/{x}/{y}.png?$q'],
        'sat': ['${t}sat/main/{z}/{x}/{y}.jpg?$q', '${t}labels/main/{z}/{x}/{y}.png?$q'],
        'hyb': ['${t}sat/main/{z}/{x}/{y}.jpg?$q', '${t}hybrid/main/{z}/{x}/{y}.png?$q'],
      }[l]!;
    }
    return esri[l]!;
  }

  static int maxZoomOf(String url) {
    if (url.contains('api.tomtom.com') || url.contains('/tt/')) return 18;
    if (url.contains('World_Imagery')) return 17; // satellite photos
    if (url.contains('/Reference/')) return 16; // names / roads drawn on top of the satellite photos
    return 17; // street map
  }

  static String attribution(String l) {
    if (Net.ttTiles()) return l == 'map' ? 'Map © TomTom' : 'Imagery and labels © TomTom';
    return {
      'map': 'Map © Esri, HERE, Garmin, OpenStreetMap contributors',
      'sat': 'Imagery © Esri, Maxar, Earthstar Geographics · Names © Esri',
      'hyb': 'Imagery © Esri, Maxar · Roads and labels © Esri',
    }[l]!;
  }

  /// MapLibre style JSON with raster layers + fonts for the app's own labels.
  static String build({required bool light, bool forOffline = false}) {
    final l = lyr();
    final t = tiles(l, light, forOffline: forOffline);
    final sources = <String, dynamic>{};
    final layers = <Map<String, dynamic>>[
      {
        'id': 'bg',
        'type': 'background',
        'paint': {'background-color': light ? '#e7e2d4' : '#0d1611'}
      }
    ];
    for (var i = 0; i < t.length; i++) {
      // Highest zoom with real pictures; beyond it the map enlarges the last real tile instead of
      // showing Esri's "Map data not yet available" placeholder.
      sources['base$i'] = {'type': 'raster', 'tiles': [t[i]], 'tileSize': 256, 'maxzoom': maxZoomOf(t[i])};
      layers.add({'id': 'base$i', 'type': 'raster', 'source': 'base$i'});
    }
    if (!forOffline && traffic() && Net.ttOn()) {
      sources['traffic'] = {
        'type': 'raster',
        'tiles': ['${Net.ttBase()}traffic/map/4/tile/flow/relative0/{z}/{x}/{y}.png?thickness=6&${Net.ttQ()}'],
        'tileSize': 256
      };
      layers.add({'id': 'traffic', 'type': 'raster', 'source': 'traffic'});
    }
    return jsonEncode({'version': 8, 'glyphs': Cfg.glyphs, 'sources': sources, 'layers': layers});
  }
}
