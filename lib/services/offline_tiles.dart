import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:path_provider/path_provider.dart';

import '../core/util.dart';
import 'map_style.dart';

/// Saves map tiles for offline use (Android & iOS; MapLibre on the web has no offline storage).
/// Like the web app: the whole trip area at zoom 6–13, each place up close (14–17) and the road route (9–14).
class OfflineTiles {
  static Future<String> _styleUrl(bool light) async {
    final dir = await getApplicationSupportDirectory();
    final f = File('${dir.path}/offline_style_${MapStyle.lyr()}.json');
    await f.writeAsString(MapStyle.build(light: light, forOffline: true));
    return Uri.file(f.path).toString();
  }

  static LatLngBounds _box(List<LL> p, double padKm) {
    var a0 = 90.0, a1 = -90.0, o0 = 180.0, o1 = -180.0;
    for (final q in p) {
      a0 = math.min(a0, q.a);
      a1 = math.max(a1, q.a);
      o0 = math.min(o0, q.o);
      o1 = math.max(o1, q.o);
    }
    final da = padKm / 111, dO = padKm / (111 * math.cos(((a0 + a1) / 2) * math.pi / 180));
    return LatLngBounds(southwest: LatLng(a0 - da, o0 - dO), northeast: LatLng(a1 + da, o1 + dO));
  }

  static Future<bool> _one(String style, LatLngBounds b, double z0, double z1, String name) async {
    try {
      await downloadOfflineRegion(
        OfflineRegionDefinition(bounds: b, minZoom: z0, maxZoom: z1, mapStyleUrl: style, includeIdeographs: false),
        metadata: {'name': name},
        onEvent: (_) {},
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Returns the number of areas saved, or -1 on the web.
  static Future<int> save(String name, List<LL> pts, List<List<LL>> paths, bool light, void Function(String) prog) async {
    if (kIsWeb || pts.isEmpty) return -1;
    final style = await _styleUrl(light);
    final jobs = <(LatLngBounds, double, double)>[];
    jobs.add((_box(pts, 3), 6.0, 13.0));
    for (final p in pts.take(40)) {
      jobs.add((_box([p], 0.8), 14.0, 17.0));
    }
    for (final path in paths) {
      if (path.length < 2) continue;
      // split the route into ~15 km pieces
      var piece = <LL>[path.first];
      var acc = 0.0;
      for (var i = 1; i < path.length; i++) {
        acc += havLL(path[i - 1], path[i]);
        piece.add(path[i]);
        if (acc > 15) {
          jobs.add((_box(piece, 1), 9.0, 14.0));
          piece = [path[i]];
          acc = 0;
        }
      }
      if (piece.length > 1) jobs.add((_box(piece, 1), 9.0, 14.0));
    }
    final list = jobs.take(120).toList();
    var ok = 0;
    for (var i = 0; i < list.length; i++) {
      prog('Saving map for offline… area ${i + 1} of ${list.length}');
      if (await _one(style, list[i].$1, list[i].$2, list[i].$3, '$name #$i')) ok++;
    }
    return ok;
  }
}
