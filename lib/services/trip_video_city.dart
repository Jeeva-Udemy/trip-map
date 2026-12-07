part of 'trip_video.dart';

// ===========================================================================================================
// 🏙️ 3D buildings for the "3D view" video: building footprints + heights from OpenFreeMap's free vector tiles
// (OpenStreetMap data, the same tiles the app's map already uses), extruded into 3D blocks and drawn on the
// tilted satellite map. No key, no cost.
// ===========================================================================================================

class _Bld {
  final List<Offset> pts; // footprint ring, world units (not closed)
  final List<int> tri; // roof triangles (indices into pts)
  final double h, h0; // top / bottom height, metres
  final Offset c; // centre (world)
  final double r; // radius (world)
  final int tone;
  _Bld(this.pts, this.tri, this.h, this.h0, this.c, this.r, this.tone);
}

/// Minimal protobuf reader (enough for Mapbox Vector Tiles).
class _Pb {
  final Uint8List b;
  int p;
  final int end;
  _Pb(this.b, [this.p = 0, int? end]) : end = end ?? b.length;
  bool get more => p < end;

  int varint() {
    var r = 0, m = 1;
    while (p < end) {
      final x = b[p++];
      r += (x & 0x7f) * m;
      if (x < 0x80) break;
      m *= 128;
    }
    return r;
  }

  void skip(int wire) {
    switch (wire) {
      case 0:
        varint();
      case 1:
        p += 8;
      case 2:
        final n = varint();
        p += n;
      case 5:
        p += 4;
      default:
        p = end;
    }
  }

  static int zz(int n) => n.isOdd ? -((n + 1) ~/ 2) : n ~/ 2;
}

class CityBuildings {
  static String? _tpl; // tile URL template from OpenFreeMap's TileJSON
  final List<_Bld> list = [];
  final Set<String> _done = {};

  static Future<String?> _template() async {
    if (_tpl != null) return _tpl;
    try {
      final r = await http.get(Uri.parse('https://tiles.openfreemap.org/planet')).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return null;
      final j = jsonDecode(r.body);
      if (j is Map && j['tiles'] is List && (j['tiles'] as List).isNotEmpty) _tpl = (j['tiles'] as List).first.toString();
    } catch (_) {}
    return _tpl;
  }

  /// Loads the buildings of zoom-14 tiles (x, y). Missing tiles / no internet: simply no buildings there.
  Future<void> load(Iterable<(int, int)> tiles, bool Function() cancelled, [void Function(double)? prog]) async {
    final tpl = await _template();
    if (tpl == null) return;
    final todo = tiles.where((t) => !_done.contains('${t.$1}/${t.$2}')).toList();
    var i = 0, done = 0;
    Future<void> worker() async {
      while (i < todo.length) {
        if (cancelled()) return;
        final (x, y) = todo[i++];
        _done.add('$x/$y');
        try {
          final u = tpl.replaceAll('{z}', '14').replaceAll('{x}', '$x').replaceAll('{y}', '$y');
          final r = await http.get(Uri.parse(u)).timeout(const Duration(seconds: 20));
          if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) {
            var b = r.bodyBytes;
            if (b.length > 2 && b[0] == 0x1f && b[1] == 0x8b) b = gunzipBytes(b);
            _parse(b, x, y);
          }
        } catch (_) {}
        prog?.call(++done / todo.length);
      }
    }

    await Future.wait(List.generate(6, (_) => worker()));
  }

  void _parse(Uint8List b, int tx, int ty) {
    final r = _Pb(b);
    while (r.more) {
      final key = r.varint();
      if (key >> 3 == 3 && key & 7 == 2) {
        final len = r.varint();
        _layer(b, r.p, r.p + len, tx, ty);
        r.p += len;
      } else {
        r.skip(key & 7);
      }
    }
  }

  void _layer(Uint8List b, int s, int e, int tx, int ty) {
    final r = _Pb(b, s, e);
    var name = '';
    var extent = 4096;
    final keys = <String>[];
    final vals = <double?>[];
    final feats = <(int, int)>[];
    while (r.more) {
      final key = r.varint(), f = key >> 3, w = key & 7;
      if (f == 1 && w == 2) {
        final n = r.varint();
        name = utf8.decode(b.sublist(r.p, r.p + n), allowMalformed: true);
        r.p += n;
        if (name != 'building') return;
      } else if (f == 2 && w == 2) {
        final n = r.varint();
        feats.add((r.p, r.p + n));
        r.p += n;
      } else if (f == 3 && w == 2) {
        final n = r.varint();
        keys.add(utf8.decode(b.sublist(r.p, r.p + n), allowMalformed: true));
        r.p += n;
      } else if (f == 4 && w == 2) {
        final n = r.varint();
        vals.add(_value(b, r.p, r.p + n));
        r.p += n;
      } else if (f == 5 && w == 0) {
        extent = r.varint();
      } else {
        r.skip(w);
      }
    }
    if (name != 'building') return;
    final hiK = keys.indexOf('render_height'), loK = keys.indexOf('render_min_height');
    const n14 = 16384.0;
    for (final (fs, fe) in feats) {
      final fr = _Pb(b, fs, fe);
      var type = 0;
      final tags = <int>[], geo = <int>[];
      while (fr.more) {
        final key = fr.varint(), f = key >> 3, w = key & 7;
        if ((f == 2 || f == 4) && w == 2) {
          final n = fr.varint(), stop = fr.p + n;
          final out = f == 2 ? tags : geo;
          while (fr.p < stop) {
            out.add(fr.varint());
          }
        } else if (f == 3 && w == 0) {
          type = fr.varint();
        } else {
          fr.skip(w);
        }
      }
      if (type != 3) continue;
      double h = 0, h0 = 0;
      for (var i = 0; i + 1 < tags.length; i += 2) {
        final v = tags[i + 1] < vals.length ? vals[tags[i + 1]] : null;
        if (tags[i] == hiK && v != null) h = v;
        if (tags[i] == loK && v != null) h0 = v;
      }
      if (h <= 0) h = 7; // ~2 floors when the height is not known
      h = h.clamp(3.0, 400.0);
      h0 = h0.clamp(0.0, h - 1);
      // geometry → rings
      final rings = <List<Offset>>[];
      List<Offset>? cur;
      var x = 0, y = 0, i = 0;
      while (i < geo.length) {
        final cmd = geo[i] & 7, cnt = geo[i] >> 3;
        i++;
        if (cmd == 1 || cmd == 2) {
          for (var k = 0; k < cnt && i + 1 < geo.length; k++) {
            x += _Pb.zz(geo[i]);
            y += _Pb.zz(geo[i + 1]);
            i += 2;
            if (cmd == 1) {
              cur = [Offset(x.toDouble(), y.toDouble())];
            } else {
              cur?.add(Offset(x.toDouble(), y.toDouble()));
            }
          }
        } else if (cmd == 7) {
          if (cur != null && cur.length >= 3) rings.add(cur);
          cur = null;
        } else {
          break;
        }
      }
      for (final ring in rings) {
        if (_area(ring) <= 0) continue; // holes (inner rings) are skipped
        final tri = _earcut(ring);
        if (tri.isEmpty) continue;
        final pts = [for (final q in ring) Offset((tx + q.dx / extent) / n14 * 256, (ty + q.dy / extent) / n14 * 256)];
        var c = Offset.zero;
        for (final q in pts) {
          c += q;
        }
        c = c / pts.length.toDouble();
        var rad = 0.0;
        for (final q in pts) {
          rad = math.max(rad, (q - c).distance);
        }
        list.add(_Bld(pts, tri, h, h0, c, rad, list.length % 5));
      }
    }
  }

  static double? _value(Uint8List b, int s, int e) {
    final r = _Pb(b, s, e);
    double? out;
    while (r.more) {
      final key = r.varint(), f = key >> 3, w = key & 7;
      if (f == 2 && w == 5) {
        out = ByteData.sublistView(b, r.p, r.p + 4).getFloat32(0, Endian.little);
        r.p += 4;
      } else if (f == 3 && w == 1) {
        out = ByteData.sublistView(b, r.p, r.p + 8).getFloat64(0, Endian.little);
        r.p += 8;
      } else if ((f == 4 || f == 5) && w == 0) {
        out = r.varint().toDouble();
      } else if (f == 6 && w == 0) {
        out = _Pb.zz(r.varint()).toDouble();
      } else {
        r.skip(w);
      }
    }
    return out;
  }

  /// Signed area in tile coordinates (y down): > 0 = outer ring.
  static double _area(List<Offset> p) {
    var a = 0.0;
    for (var i = 0; i < p.length; i++) {
      final q = p[i], n = p[(i + 1) % p.length];
      a += q.dx * n.dy - n.dx * q.dy;
    }
    return a / 2;
  }

  /// Ear clipping: triangles of a simple polygon (roofs).
  static List<int> _earcut(List<Offset> p) {
    final n = p.length;
    if (n < 3) return const [];
    final sg = _area(p) >= 0 ? 1.0 : -1.0;
    final idx = List<int>.generate(n, (i) => i);
    final out = <int>[];
    double cr(Offset a, Offset b, Offset c) => (b.dx - a.dx) * (c.dy - a.dy) - (b.dy - a.dy) * (c.dx - a.dx);
    var guard = 0;
    while (idx.length > 3 && guard++ < n * n) {
      var cut = false;
      for (var i = 0; i < idx.length; i++) {
        final ia = idx[(i - 1 + idx.length) % idx.length], ib = idx[i], ic = idx[(i + 1) % idx.length];
        final a = p[ia], b0 = p[ib], c = p[ic];
        if (cr(a, b0, c) * sg <= 0) continue; // reflex corner
        var inside = false;
        for (final j in idx) {
          if (j == ia || j == ib || j == ic) continue;
          final q = p[j];
          if (cr(a, b0, q) * sg > 0 && cr(b0, c, q) * sg > 0 && cr(c, a, q) * sg > 0) {
            inside = true;
            break;
          }
        }
        if (inside) continue;
        out.addAll([ia, ib, ic]);
        idx.removeAt(i);
        cut = true;
        break;
      }
      if (!cut) break;
    }
    // what is left (normally the last triangle; a fan for odd shapes)
    for (var i = 1; i + 1 < idx.length; i++) {
      out.addAll([idx[0], idx[i], idx[i + 1]]);
    }
    return out;
  }
}
