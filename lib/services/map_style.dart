import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;

import '../core/config.dart';
import '../core/store.dart';
import 'google_map.dart';
import 'net.dart';

/// Map pictures.
///  - 'map' (default): a clean vector map drawn by the app (OpenFreeMap / OpenStreetMap data, free, no key),
///    light like Google Maps by day, dark navy like a car screen at night; Esri street map when offline.
///  - 'sat' / 'hyb': satellite photos (Esri), or TomTom when chosen.
///  - admins can also choose Google's map (see [GMap]).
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

  /// Set while a style without Google is built (see [build]).
  static bool _noGoogle = false;
  static bool _google() => !_noGoogle && GMap.on;

  /// Which Google map is shown: map / dark / terrain / sat / hyb.
  static String googleKind() => GMap.kind(lyr(), dark: theme() == 'dark', hills: terrain());

  static String lyr() {
    final v = Store.ls('lyr')?.toString();
    return v == 'map' || v == 'hyb' || v == 'sat' ? v! : 'map'; // default: Map (the old 'classic' → Map)
  }

  /// Map colours: 'light' (default) or 'dark'.
  static String theme() => Store.ls('mapTheme')?.toString() == 'dark' ? 'dark' : 'light';

  static void setTheme(String v) => Store.lsSet('mapTheme', v == 'dark' ? 'dark' : null);

  /// Dark map? (chosen in Map style; the app's own Day / Night theme doesn't change the map)
  static bool dark(bool appLight) => theme() == 'dark';

  /// Is the map picture dark (for label colours on top of it)? Satellite photos count as dark.
  static bool darkBase(bool appLight) {
    final l = lyr();
    if (l == 'sat' || l == 'hyb') return true;
    if (vector() || Net.ttTiles() || _google()) return dark(appLight);
    return false; // Esri street map is always light
  }

  /// The vector map — online, and offline too: "Save offline" stores this same map on the phone, so it keeps
  /// drawing from there. (Switching to a different map when offline showed an empty map: that one wasn't saved.)
  static bool vector() => lyr() == 'map' && !Net.ttTiles() && !_google();

  /// Satellite / Hybrid drawn like Google Maps: sharp photos with the app's own crisp roads and names on top
  /// (online; offline the saved Esri pictures are used).
  static bool satVector() => (lyr() == 'sat' || lyr() == 'hyb') && !Net.ttTiles() && !_google();

  /// Changes when the map has to be drawn again (map colours, vector ↔ offline pictures, hills).
  static String key(bool appLight) => '${dark(appLight)}|${vector()}|${satVector()}|${terrain()}|${GMap.on ? GMap.pass.hashCode : ''}';

  /// Hills on the map: shaded relief everywhere, real 3D terrain in the browser (MapLibre GL JS).
  /// Free Terrarium elevation tiles (Mapzen / AWS open data). Tilt the map with two fingers to see it.
  static bool terrain() => Store.ls('terrain') == 1;
  static void setTerrain(bool v) => Store.lsSet('terrain', v ? 1 : null);

  static const _dem = 'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png';

  static Map<String, dynamic> _withTerrain(Map<String, dynamic> st, bool dk) {
    if (!terrain() || !Net.online) return st;
    final src = Map<String, dynamic>.from(asMapS(st['sources']));
    src['dem'] = {'type': 'raster-dem', 'tiles': [_dem], 'tileSize': 256, 'encoding': 'terrarium', 'maxzoom': 15};
    final layers = List<Map<String, dynamic>>.from((st['layers'] as List).map((x) => Map<String, dynamic>.from(x as Map)));
    // the shading goes under the roads and names (above land, water and photos)
    var at = layers.indexWhere((l) => l['type'] == 'line' || l['type'] == 'symbol');
    if (at < 0) at = layers.length;
    layers.insert(at, {
      'id': 'hills',
      'type': 'hillshade',
      'source': 'dem',
      'paint': {
        'hillshade-exaggeration': dk ? .35 : .5,
        'hillshade-shadow-color': dk ? '#000000' : '#473B24',
        'hillshade-highlight-color': dk ? '#2a3a30' : '#ffffff',
      }
    });
    final out = <String, dynamic>{...st, 'sources': src, 'layers': layers};
    if (kIsWeb) {
      // 3D hills (MapLibre GL JS); the phone apps' map engine draws the shading only
      src['dem3d'] = {'type': 'raster-dem', 'tiles': [_dem], 'tileSize': 256, 'encoding': 'terrarium', 'maxzoom': 15};
      out['terrain'] = {'source': 'dem3d', 'exaggeration': 1.4};
    }
    return out;
  }

  static Map<String, dynamic> asMapS(dynamic v) => v is Map ? v.map((k, x) => MapEntry(k.toString(), x)) : <String, dynamic>{};

  static bool traffic() => Store.ls('traffic') != null;

  static List<String> tiles(String l0, bool light, {bool forOffline = false}) {
    final l = l0 == 'classic' ? 'map' : l0;
    if (!forOffline && _google()) return [GMap.tiles(googleKind(), traffic())];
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
    if (url.contains('/gm/tile/')) return url.contains('/sat/') || url.contains('/hyb/') ? 19 : 20;
    if (url.contains('api.tomtom.com') || url.contains('/tt/')) return 18;
    if (url.contains('World_Imagery')) return 17; // satellite photos
    if (url.contains('/Reference/')) return 16; // names / roads drawn on top of the satellite photos
    return 17; // street map
  }

  static String attribution(String l0) {
    if (_google()) return 'Google Maps${GMap.copyright.value.isNotEmpty ? ' · ${GMap.copyright.value}' : ''}';
    if (Net.ttTiles()) return l0 == 'map' || l0 == 'classic' ? 'Map © TomTom' : 'Imagery and labels © TomTom';
    if (satVector()) return 'Imagery © Esri, Maxar, Earthstar Geographics · Roads and names © OpenStreetMap contributors';
    if (l0 == 'map' && vector()) return '© OpenFreeMap · © OpenMapTiles · © OpenStreetMap contributors';
    final l = l0 == 'classic' ? 'map' : l0;
    return {
      'map': 'Map © Esri, HERE, Garmin, OpenStreetMap contributors',
      'sat': 'Imagery © Esri, Maxar, Earthstar Geographics · Names © Esri',
      'hyb': 'Imagery © Esri, Maxar · Roads and labels © Esri',
    }[l]!;
  }

  /// MapLibre style JSON with raster layers + fonts for the app's own labels.
  /// [google] false: never Google's map, even when the admin chose it (Google's terms don't allow taking places and
  /// addresses from its map into our own database, so the location picker uses the normal map).
  static String build({required bool light, bool forOffline = false, bool google = true}) {
    _noGoogle = !google;
    try {
      return _build(light: light, forOffline: forOffline);
    } finally {
      _noGoogle = false;
    }
  }

  static String _build({required bool light, required bool forOffline}) {
    final l = lyr();
    final dk = dark(light);
    // the offline copy is the same map as on screen (TomTom tiles and traffic can't be saved)
    if (forOffline ? l == 'map' || l == 'classic' : vector()) return jsonEncode(forOffline ? _vector(dk) : _withTerrain(_vector(dk), dk));
    if (forOffline ? l == 'sat' || l == 'hyb' : satVector()) {
      return jsonEncode(forOffline ? _satellite(l == 'hyb') : _withTerrain(_satellite(l == 'hyb'), true));
    }
    final t = tiles(l, !dk, forOffline: forOffline);
    final sources = <String, dynamic>{};
    final layers = <Map<String, dynamic>>[
      {
        'id': 'bg',
        'type': 'background',
        'paint': {'background-color': !dk ? '#e7e2d4' : '#0d1611'}
      }
    ];
    for (var i = 0; i < t.length; i++) {
      // Highest zoom with real pictures; beyond it the map enlarges the last real tile instead of
      // showing Esri's "Map data not yet available" placeholder.
      sources['base$i'] = {'type': 'raster', 'tiles': [t[i]], 'tileSize': 256, 'maxzoom': maxZoomOf(t[i])};
      layers.add({'id': 'base$i', 'type': 'raster', 'source': 'base$i'});
    }
    if (!forOffline && traffic() && Net.ttOn() && !_google()) { // (Google's pictures have their own traffic)
      sources['traffic'] = {
        'type': 'raster',
        'tiles': ['${Net.ttBase()}traffic/map/4/tile/flow/relative0/{z}/{x}/{y}.png?thickness=6&${Net.ttQ()}'],
        'tileSize': 256
      };
      layers.add({'id': 'traffic', 'type': 'raster', 'source': 'traffic'});
    }
    final st = {'version': 8, 'glyphs': Cfg.glyphs, 'sources': sources, 'layers': layers};
    return jsonEncode(forOffline || _google() ? st : _withTerrain(st, dk)); // (Google has its own hills)
  }

  // ---------------------------------------------------------------- the app's own vector map
  static const _omt = 'https://tiles.openfreemap.org/planet';

  static List<dynamic> _w(List<num> zw) => [
        'interpolate',
        ['exponential', 1.5],
        ['zoom'],
        ...zw
      ];
  static List<dynamic> _cls(List<String> c) => [
        'match',
        ['get', 'class'],
        c,
        true,
        false
      ];
  static const _name = [
    'coalesce',
    ['get', 'name:en'],
    ['get', 'name:latin'],
    ['get', 'name']
  ];

  /// Names of places on the map like Google Maps: shops, restaurants, hotels, hospitals, schools, temples,
  /// banks, petrol bunks, bus stands, tourist spots, parks, hills… — a coloured dot and the name.
  /// Important places show from zoom 14, the rest as you zoom in. [sat] = on satellite photos (white text).
  static List<Map<String, dynamic>> _poiLayers({required bool dark, bool sat = false}) {
    final col = [
      'match',
      ['get', 'class'],
      ['restaurant', 'fast_food', 'cafe', 'bar', 'beer', 'ice_cream', 'bakery', 'food'], '#e8710a',
      ['shop', 'grocery', 'clothing_store', 'shoes', 'jewelry', 'mobile_phone', 'hardware', 'furniture', 'electronics',
        'books', 'gift', 'florist', 'alcohol_shop', 'convenience', 'supermarket', 'marketplace', 'laundry', 'hairdresser'],
      '#1a73e8',
      ['lodging', 'campsite'], '#e04a8a',
      ['hospital', 'doctors', 'dentist', 'pharmacy', 'veterinary', 'clinic'], '#d93025',
      ['school', 'college', 'library', 'kindergarten', 'university'], '#8d6e63',
      ['place_of_worship', 'religion'], '#7b6f5c',
      ['attraction', 'museum', 'monument', 'castle', 'art_gallery', 'viewpoint', 'information', 'zoo', 'theme_park'], '#0f9d58',
      ['park', 'garden', 'playground', 'pitch', 'golf', 'stadium', 'swimming'], '#188038',
      ['bus', 'railway', 'aerialway', 'ferry_terminal', 'harbor', 'airport', 'fuel', 'parking', 'car', 'bicycle'], '#5c6bc0',
      ['bank', 'atm', 'post', 'town_hall', 'police', 'fire_station', 'office', 'prison'], '#607d8b',
      '#78909c'
    ];
    final txt = sat ? '#ffffff' : col;
    final halo = sat ? '#000000' : (dark ? '#0b1424' : '#ffffff');
    // rank: lower = better known. Zoom 14: the well-known ones; 15: most; 16+: all.
    List<dynamic> rk(num lo, num hi) => ['all', ['>=', ['coalesce', ['get', 'rank'], 99], lo], ['<', ['coalesce', ['get', 'rank'], 99], hi]];
    final out = <Map<String, dynamic>>[];
    for (final g in [(14, rk(0, 15)), (15, rk(15, 25)), (16, rk(25, 1000))]) {
      final f = ['all', ['has', 'name'], g.$2];
      out.add({
        'id': 'poi-dot-${g.$1}', 'type': 'circle', 'source': 'omt', 'source-layer': 'poi', 'minzoom': g.$1, 'filter': f,
        'paint': {
          'circle-radius': _w([14, 3.5, 18, 5.5]), 'circle-color': col,
          'circle-stroke-color': sat ? '#000000' : (dark ? '#0b1424' : '#ffffff'), 'circle-stroke-width': 1.2
        }
      });
      out.add({
        'id': 'poi-name-${g.$1}', 'type': 'symbol', 'source': 'omt', 'source-layer': 'poi', 'minzoom': g.$1, 'filter': f,
        'layout': {
          'text-field': _name, 'text-font': Cfg.fontRegular, 'text-size': _w([14, 10.5, 18, 13]), 'text-max-width': 9,
          'text-variable-anchor': ['left', 'right', 'top', 'bottom'], 'text-radial-offset': .7, 'text-justify': 'auto',
          'text-padding': 2, 'symbol-sort-key': ['coalesce', ['get', 'rank'], 99]
        },
        'paint': {'text-color': txt, 'text-halo-color': halo, 'text-halo-width': 1.4}
      });
    }
    out.addAll([
      {
        'id': 'park-name', 'type': 'symbol', 'source': 'omt', 'source-layer': 'park', 'minzoom': 12, 'filter': ['has', 'name'],
        'layout': {'text-field': _name, 'text-font': Cfg.fontRegular, 'text-size': 11.5, 'text-max-width': 8},
        'paint': {'text-color': sat ? '#d7f5d0' : (dark ? '#6fbf8f' : '#2e7d32'), 'text-halo-color': halo, 'text-halo-width': 1.4}
      },
      {
        'id': 'peak-name', 'type': 'symbol', 'source': 'omt', 'source-layer': 'mountain_peak', 'minzoom': 11, 'filter': ['has', 'name'],
        'layout': {'text-field': _name, 'text-font': Cfg.fontRegular, 'text-size': 11, 'text-max-width': 8},
        'paint': {'text-color': sat ? '#ffffff' : (dark ? '#c9b48a' : '#6d4c41'), 'text-halo-color': halo, 'text-halo-width': 1.4}
      },
      {
        'id': 'airport-name', 'type': 'symbol', 'source': 'omt', 'source-layer': 'aerodrome_label', 'minzoom': 9, 'filter': ['has', 'name'],
        'layout': {'text-field': _name, 'text-font': Cfg.fontRegular, 'text-size': 12, 'text-max-width': 9},
        'paint': {'text-color': sat ? '#ffffff' : '#5c6bc0', 'text-halo-color': halo, 'text-halo-width': 1.5}
      },
      {
        'id': 'water-name', 'type': 'symbol', 'source': 'omt', 'source-layer': 'water_name', 'minzoom': 11, 'filter': ['has', 'name'],
        'layout': {'text-field': _name, 'text-font': Cfg.fontRegular, 'text-size': 11.5, 'text-max-width': 8},
        'paint': {'text-color': sat ? '#bfe3ff' : (dark ? '#6fa8dc' : '#1a6fb5'), 'text-halo-color': halo, 'text-halo-width': 1.3}
      },
    ]);
    if (sat) out.removeWhere((x) => x['id'] == 'water-name'); // the satellite map has its own
    return out;
  }

  /// Names of states (zoomed out) and of every town, village and locality (zoomed in), like Google Maps.
  static List<Map<String, dynamic>> _placeLayers(String lbl, String place, String halo, double hw) => [
        {
          'id': 'place-state', 'type': 'symbol', 'source': 'omt', 'source-layer': 'place', 'minzoom': 4, 'maxzoom': 8,
          'filter': _cls(['state']),
          'layout': {'text-field': _name, 'text-font': Cfg.fontRegular, 'text-size': 12, 'text-transform': 'uppercase', 'text-letter-spacing': .1},
          'paint': {'text-color': lbl, 'text-halo-color': halo, 'text-halo-width': hw}
        },
        {
          'id': 'place-small', 'type': 'symbol', 'source': 'omt', 'source-layer': 'place', 'minzoom': 9,
          'filter': _cls(['village', 'suburb', 'neighbourhood', 'quarter', 'hamlet', 'locality', 'isolated_dwelling']),
          'layout': {
            'text-field': _name, 'text-font': Cfg.fontRegular, 'text-size': _w([9, 10, 13, 12, 16, 14]), 'text-max-width': 8,
            'symbol-sort-key': ['coalesce', ['get', 'rank'], 99]
          },
          'paint': {'text-color': lbl, 'text-halo-color': halo, 'text-halo-width': hw}
        },
        {
          'id': 'place-town', 'type': 'symbol', 'source': 'omt', 'source-layer': 'place', 'minzoom': 4,
          'filter': _cls(['city', 'town']),
          'layout': {'text-field': _name, 'text-font': Cfg.fontBold, 'text-size': _w([5, 11, 10, 14, 14, 17]), 'text-max-width': 8},
          'paint': {'text-color': place, 'text-halo-color': halo, 'text-halo-width': hw + .3}
        },
      ];

  /// Google-Maps-like Satellite and Hybrid: photos, then (Hybrid) every road drawn clearly — highways yellow,
  /// main roads white, small roads faint — and white names with a dark outline that stay readable on any photo.
  /// Satellite shows the photos with only the main roads and the names of places, like Google's satellite view.
  static Map<String, dynamic> _satellite(bool hybrid) {
    final layers = <Map<String, dynamic>>[
      {'id': 'bg', 'type': 'background', 'paint': {'background-color': '#1b2a1f'}},
      {
        'id': 'photo', 'type': 'raster', 'source': 'photo',
        // a touch more contrast and colour: Google's photos look crisper than the raw Esri ones
        'paint': {'raster-contrast': .08, 'raster-saturation': .12, 'raster-fade-duration': 150}
      },
      {
        'id': 'boundary', 'type': 'line', 'source': 'omt', 'source-layer': 'boundary',
        'filter': ['<=', ['get', 'admin_level'], 4],
        'paint': {'line-color': '#ffffff', 'line-opacity': .6, 'line-width': 1, 'line-dasharray': [3, 2]}
      },
    ];
    // roads: thin dark outline + colour, so they stand out on the photos
    final groups = [
      if (hybrid) ('minor', ['minor', 'service'], 13, '#ffffff', .55, [13, .6, 16, 3, 18, 8]),
      ('major', ['primary', 'secondary', 'tertiary'], hybrid ? 8 : 10, '#ffffff', hybrid ? .85 : .6, [8, .6, 12, 1.8, 16, 6, 18, 14]),
      ('hw', ['motorway', 'trunk'], 5, '#f9d26b', hybrid ? .95 : .8, [5, .8, 10, 2, 14, 5, 16, 9, 18, 18]),
    ];
    for (final g in groups) {
      final f = _cls(g.$2);
      layers.add({
        'id': 's-${g.$1}-case', 'type': 'line', 'source': 'omt', 'source-layer': 'transportation', 'minzoom': g.$3,
        'filter': f, 'layout': {'line-join': 'round', 'line-cap': 'round'},
        'paint': {
          'line-color': '#000000',
          'line-opacity': g.$5 * .45,
          'line-width': _w([for (var i = 0; i < g.$6.length; i++) i.isOdd ? g.$6[i] + 1.6 : g.$6[i]])
        }
      });
      layers.add({
        'id': 's-${g.$1}', 'type': 'line', 'source': 'omt', 'source-layer': 'transportation', 'minzoom': g.$3,
        'filter': f, 'layout': {'line-join': 'round', 'line-cap': 'round'},
        'paint': {'line-color': g.$4, 'line-opacity': g.$5, 'line-width': _w(g.$6)}
      });
    }
    const halo = '#000000';
    layers.addAll([
      if (hybrid)
        {
          'id': 's-road-name', 'type': 'symbol', 'source': 'omt', 'source-layer': 'transportation_name', 'minzoom': 13,
          'layout': {'symbol-placement': 'line', 'text-field': _name, 'text-font': Cfg.fontRegular, 'text-size': _w([13, 10.5, 17, 13])},
          'paint': {'text-color': '#ffffff', 'text-halo-color': halo, 'text-halo-width': 1.6, 'text-halo-blur': .5}
        },
      {
        'id': 's-road-ref', 'type': 'symbol', 'source': 'omt', 'source-layer': 'transportation_name', 'minzoom': 8,
        'filter': ['all', _cls(['motorway', 'trunk', 'primary']), ['has', 'ref']],
        'layout': {
          'symbol-placement': 'line', 'symbol-spacing': 400, 'text-field': ['get', 'ref'], 'text-font': Cfg.fontBold,
          'text-size': 10.5, 'text-rotation-alignment': 'viewport'
        },
        'paint': {'text-color': '#3c2f00', 'text-halo-color': '#f9d26b', 'text-halo-width': 3}
      },
      {
        'id': 's-water-name', 'type': 'symbol', 'source': 'omt', 'source-layer': 'water_name', 'minzoom': 11,
        'layout': {'text-field': _name, 'text-font': Cfg.fontRegular, 'text-size': 11.5},
        'paint': {'text-color': '#bfe3ff', 'text-halo-color': halo, 'text-halo-width': 1.4}
      },
      // Hybrid: shops, hotels, temples… like Google's hybrid view (Satellite keeps only the main names)
      if (hybrid) ..._poiLayers(dark: true, sat: true),
      ..._placeLayers('#ffffff', '#ffffff', halo, 1.6),
    ]);
    return {
      'version': 8,
      'glyphs': Cfg.glyphs,
      'sources': {
        'photo': {'type': 'raster', 'tiles': [esri['sat']![0]], 'tileSize': 256, 'maxzoom': maxZoomOf(esri['sat']![0])},
        'omt': {'type': 'vector', 'url': _omt},
      },
      'layers': layers,
    };
  }

  /// Light (Google-Maps-like) or dark (navy, like a car screen) map from OpenStreetMap vector tiles.
  /// Bridges / flyovers get a darker outline so you can tell them from the service road beside them.
  static Map<String, dynamic> _vector(bool dark) {
    final c = dark
        ? {
            'bg': '#0b1424', 'res': '#0f1a2d', 'park': '#0f2622', 'wood': '#0e231f', 'water': '#0a2742',
            'bld': '#15223a', 'minor': '#22385a', 'minorC': '#0b1424', 'major': '#2e4c7a', 'majorC': '#0b1424',
            'hw': '#3d68a8', 'hwC': '#0b1424', 'bridgeC': '#8fb3ea', 'rail': '#2a3a55', 'lbl': '#9db3d6',
            'halo': '#0b1424', 'place': '#d3def0', 'bnd': '#3b4a66'
          }
        : {
            'bg': '#f3f1ec', 'res': '#eceae4', 'park': '#cfe8c8', 'wood': '#c3e0b9', 'water': '#a8d4f5',
            'bld': '#e2dfd8', 'minor': '#ffffff', 'minorC': '#d9d6cf', 'major': '#ffffff', 'majorC': '#c4c0b8',
            'hw': '#fcd58e', 'hwC': '#e0a64a', 'bridgeC': '#7d7a74', 'rail': '#c2bfb8', 'lbl': '#5f6368',
            'halo': '#ffffff', 'place': '#3c4043', 'bnd': '#a49fb8'
          };
    final layers = <Map<String, dynamic>>[
      {'id': 'bg', 'type': 'background', 'paint': {'background-color': c['bg']}},
      {
        'id': 'landuse-res', 'type': 'fill', 'source': 'omt', 'source-layer': 'landuse',
        'filter': _cls(['residential', 'suburb', 'neighbourhood']), 'paint': {'fill-color': c['res']}
      },
      {
        'id': 'wood', 'type': 'fill', 'source': 'omt', 'source-layer': 'landcover',
        'filter': _cls(['wood', 'forest']), 'paint': {'fill-color': c['wood'], 'fill-opacity': .8}
      },
      {
        'id': 'grass', 'type': 'fill', 'source': 'omt', 'source-layer': 'landcover',
        'filter': _cls(['grass', 'farmland', 'scrub']), 'paint': {'fill-color': c['park'], 'fill-opacity': .45}
      },
      {'id': 'park', 'type': 'fill', 'source': 'omt', 'source-layer': 'park', 'paint': {'fill-color': c['park']}},
      {'id': 'water', 'type': 'fill', 'source': 'omt', 'source-layer': 'water', 'paint': {'fill-color': c['water']}},
      {
        'id': 'waterway', 'type': 'line', 'source': 'omt', 'source-layer': 'waterway',
        'paint': {'line-color': c['water'], 'line-width': _w([8, .5, 14, 2, 18, 5])}
      },
      {
        'id': 'building', 'type': 'fill', 'source': 'omt', 'source-layer': 'building', 'minzoom': 14,
        'paint': {'fill-color': c['bld'], 'fill-opacity': .9}
      },
      {
        'id': 'rail', 'type': 'line', 'source': 'omt', 'source-layer': 'transportation', 'minzoom': 10,
        'filter': _cls(['rail', 'transit']),
        'paint': {'line-color': c['rail'], 'line-width': _w([10, .6, 16, 2]), 'line-dasharray': [3, 2]}
      },
      {
        'id': 'boundary', 'type': 'line', 'source': 'omt', 'source-layer': 'boundary',
        'filter': ['<=', ['get', 'admin_level'], 4],
        'paint': {'line-color': c['bnd'], 'line-width': 1, 'line-dasharray': [3, 2]}
      },
    ];
    // roads: outline then fill, minor → major → highways; bridges / flyovers again on top with a dark outline
    const groups = [
      ('minor', ['minor', 'service', 'track'], 12, [12, .5, 14, 2.2, 16, 6, 18, 16], [12, 1, 14, 3.6, 16, 8, 18, 19]),
      ('major', ['primary', 'secondary', 'tertiary'], 7, [8, .5, 10, 1.2, 12, 2.6, 14, 5, 16, 10, 18, 22],
          [8, 1, 10, 2, 12, 4, 14, 7, 16, 13, 18, 26]),
      ('hw', ['motorway', 'trunk'], 4, [5, .7, 8, 1.6, 10, 2.6, 12, 4, 14, 7, 16, 13, 18, 26],
          [5, 1, 8, 2.6, 10, 3.8, 12, 5.6, 14, 9.5, 16, 16.5, 18, 30]),
    ];
    for (final bridge in [false, true]) {
      final bf = bridge ? ['==', ['get', 'brunnel'], 'bridge'] : ['!=', ['get', 'brunnel'], 'bridge'];
      for (final g in groups) {
        final f = ['all', _cls(g.$2), bf];
        layers.add({
          'id': 'r-${g.$1}-case${bridge ? '-br' : ''}', 'type': 'line', 'source': 'omt', 'source-layer': 'transportation',
          'minzoom': bridge ? 13 : g.$3, 'filter': f,
          'layout': {'line-join': 'round', 'line-cap': bridge ? 'butt' : 'round'},
          'paint': {'line-color': bridge ? c['bridgeC'] : c['${g.$1}C'], 'line-width': _w(g.$5)}
        });
        layers.add({
          'id': 'r-${g.$1}${bridge ? '-br' : ''}', 'type': 'line', 'source': 'omt', 'source-layer': 'transportation',
          'minzoom': bridge ? 13 : g.$3, 'filter': f,
          'layout': {'line-join': 'round', 'line-cap': 'round'},
          'paint': {'line-color': c[g.$1], 'line-width': _w(g.$4)}
        });
      }
    }
    layers.addAll([
      {
        'id': 'road-name', 'type': 'symbol', 'source': 'omt', 'source-layer': 'transportation_name', 'minzoom': 13,
        'layout': {
          'symbol-placement': 'line', 'text-field': _name, 'text-font': Cfg.fontRegular,
          'text-size': _w([13, 10, 17, 13]), 'text-max-angle': 30
        },
        'paint': {'text-color': c['lbl'], 'text-halo-color': c['halo'], 'text-halo-width': 1.5}
      },
      {
        'id': 'road-ref', 'type': 'symbol', 'source': 'omt', 'source-layer': 'transportation_name', 'minzoom': 8,
        'filter': ['all', _cls(['motorway', 'trunk', 'primary']), ['has', 'ref']],
        'layout': {
          'symbol-placement': 'line', 'symbol-spacing': 400, 'text-field': ['get', 'ref'], 'text-font': Cfg.fontBold,
          'text-size': 10.5, 'text-rotation-alignment': 'viewport'
        },
        'paint': {'text-color': dark ? '#0b1424' : '#ffffff', 'text-halo-color': dark ? '#7fa6e0' : '#5f6368', 'text-halo-width': 3}
      },
      ..._poiLayers(dark: dark),
      ..._placeLayers(c['lbl']!, c['place']!, c['halo']!, 1.5),
    ]);
    final sources = <String, dynamic>{
      'omt': {'type': 'vector', 'url': _omt}
    };
    if (traffic() && Net.ttOn()) {
      sources['traffic'] = {
        'type': 'raster',
        'tiles': ['${Net.ttBase()}traffic/map/4/tile/flow/relative0/{z}/{x}/{y}.png?thickness=6&${Net.ttQ()}'],
        'tileSize': 256
      };
      // traffic under the road names
      layers.insert(layers.indexWhere((x) => x['id'] == 'road-name'), {'id': 'traffic', 'type': 'raster', 'source': 'traffic'});
    }
    return {'version': 8, 'glyphs': Cfg.glyphs, 'sources': sources, 'layers': layers};
  }
}
