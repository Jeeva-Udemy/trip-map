import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:path_provider/path_provider.dart';

import '../core/util.dart';
import 'map_style.dart';

/// Saves map tiles for offline use (Android & iOS; MapLibre on the web has no offline storage).
/// Like the web app: the whole trip area at zoom 6–13, each place up close (14–17) and the road route (9–14).
///
/// The saved map is the very map you see online (the vector map, or the satellite photos), so offline the
/// map keeps drawing it from the phone. Before, a different map (Esri pictures) was saved, the download was
/// reported as done before any tile had arrived, and offline only the route was left on an empty map.
class OfflineTiles {
  static bool _limitSet = false;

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

  /// Downloads one area and waits until its tiles are really on the phone (or it fails / takes too long;
  /// a slow area keeps downloading in the background).
  static Future<bool> _one(String style, LatLngBounds b, double z0, double z1, String name, void Function(int pct) pct) async {
    final done = Completer<bool>();
    try {
      await downloadOfflineRegion(
        OfflineRegionDefinition(bounds: b, minZoom: z0, maxZoom: z1, mapStyleUrl: style, includeIdeographs: false),
        metadata: {'name': name},
        onEvent: (e) {
          if (e is Success) {
            if (!done.isCompleted) done.complete(true);
          } else if (e is Error) {
            if (!done.isCompleted) done.complete(false);
          } else if (e is InProgress) {
            pct(e.progress.round());
          }
        },
      );
      return await done.future.timeout(const Duration(minutes: 3), onTimeout: () => true);
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------- whole regions ("Download Tamil Nadu")
  static const _reg = 'region:';

  /// Map tiles a region needs at zoom [z0]–[z1] (to show the size before downloading).
  static int tileCount(double s, double w, double n, double e, int z0, int z1) {
    var c = 0;
    for (var z = z0; z <= z1; z++) {
      final k = math.pow(2, z).toDouble();
      int x(double lng) => ((lng + 180) / 360 * k).floor();
      int y(double lat) {
        final r = lat * math.pi / 180;
        return ((1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2 * k).floor();
      }

      c += (x(e) - x(w) + 1) * (y(s) - y(n) + 1);
    }
    return c;
  }

  /// About how many bytes the map of a region takes (vector tiles ~18 KB on average, photos ~25 KB).
  static int sizeOf(double s, double w, double n, double e, int z1) =>
      tileCount(s, w, n, e, 5, z1) * (MapStyle.lyr() == 'map' ? 18000 : 25000);

  /// Saves the map of a whole region (zoom 5–[z1]) for offline use. [pct] gets 0–100.
  static Future<bool> saveRegion(String name, double s, double w, double n, double e, bool light, int z1, void Function(int pct) pct) async {
    if (kIsWeb) return false;
    final style = await _styleUrl(light);
    if (!_limitSet) {
      try {
        await setOfflineTileCountLimit(100000);
        _limitSet = true;
      } catch (_) {}
    }
    await deleteRegion(name); // an older copy of the same region
    final done = Completer<bool>();
    try {
      await downloadOfflineRegion(
        OfflineRegionDefinition(
            bounds: LatLngBounds(southwest: LatLng(s, w), northeast: LatLng(n, e)),
            minZoom: 5,
            maxZoom: z1.toDouble(),
            mapStyleUrl: style,
            includeIdeographs: false),
        metadata: {'name': '$_reg$name', 'z': z1, 'at': DateTime.now().millisecondsSinceEpoch},
        onEvent: (ev) {
          if (ev is Success) {
            if (!done.isCompleted) done.complete(true);
          } else if (ev is Error) {
            if (!done.isCompleted) done.complete(false);
          } else if (ev is InProgress) {
            pct(ev.progress.round());
          }
        },
      );
      return await done.future;
    } catch (_) {
      return false;
    }
  }

  /// The regions saved on the phone: name → when (ms).
  static Future<Map<String, int>> regions() async {
    if (kIsWeb) return {};
    try {
      final l = await getListOfRegions();
      return {
        for (final r in l)
          if (r.metadata['name']?.toString().startsWith(_reg) == true)
            r.metadata['name'].toString().substring(_reg.length): toI(r.metadata['at'])
      };
    } catch (_) {
      return {};
    }
  }

  /// The regions saved on the phone: name → (when (ms), most zoom).
  static Future<Map<String, (int, int)>> regionInfo() async {
    if (kIsWeb) return {};
    try {
      final l = await getListOfRegions();
      return {
        for (final r in l)
          if (r.metadata['name']?.toString().startsWith(_reg) == true)
            r.metadata['name'].toString().substring(_reg.length): (toI(r.metadata['at']), toI(r.metadata['z'], 11))
      };
    } catch (_) {
      return {};
    }
  }

  static Future<void> deleteRegion(String name) async {
    if (kIsWeb) return;
    try {
      for (final r in await getListOfRegions()) {
        if (r.metadata['name']?.toString() == '$_reg$name') await deleteOfflineRegion(r.id);
      }
    } catch (_) {}
  }

  /// Returns the number of areas saved, or -1 on the web.
  static Future<int> save(String name, List<LL> pts, List<List<LL>> paths, bool light, void Function(String) prog) async {
    if (kIsWeb || pts.isEmpty) return -1;
    final style = await _styleUrl(light);
    if (!_limitSet) {
      // MapLibre's default (6 000 tiles) dropped the whole-trip area of a long trip
      try {
        await setOfflineTileCountLimit(100000);
        _limitSet = true;
      } catch (_) {}
    }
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
      final head = 'Saving map for offline… area ${i + 1} of ${list.length}';
      prog(head);
      if (await _one(style, list[i].$1, list[i].$2, list[i].$3, '$name #$i', (p) => prog('$head · $p%'))) ok++;
    }
    return ok;
  }
}
