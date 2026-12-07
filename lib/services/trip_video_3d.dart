part of 'trip_video.dart';

// ===========================================================================================================
// 🧭 3D trip video (separate from the normal trip video, "3D view" button).
//
// Hybrid of the tilted 3D map and street-level pictures:
//  - roads between places: the same tilted 3D map animation as the normal video;
//  - at each place: the camera dives down onto the pin (zoom + 45° tilt) and cross-fades into a street-level
//    photo of the place (Mapillary: free, open imagery, CC BY-SA). 360° panoramas slowly turn 40° towards the
//    place, normal photos get a slow pan/zoom. A mini-map in the corner shows where the car is on the route.
//  - no street photo near the place (parks, meadows, trails): a 3D orbit around the pin on the tilted
//    satellite map instead.
// Everything here only adds to TripVideo; the normal video is not changed.
// ===========================================================================================================

/// A street-level picture near a place.
class StreetShot {
  final Uint8List bytes; // kept compressed until its scene is drawn (keeps memory low)
  final bool pano; // 360° equirectangular panorama
  final double lookX; // panoramas: x position (0..1) in the picture that faces the place
  ui.Image? img;
  StreetShot(this.bytes, this.pano, this.lookX);

  Future<void> decode() async {
    if (img != null) return;
    final codec = await ui.instantiateImageCodec(bytes);
    img = (await codec.getNextFrame()).image;
  }

  void dispose() {
    img?.dispose();
    img = null;
  }
}

/// Street-level pictures from Mapillary (free; needs a free client token: --dart-define=MAPILLARY_TOKEN=MLY|...).
class StreetView {
  static const token = String.fromEnvironment('MAPILLARY_TOKEN');
  static bool get on => token.isNotEmpty;

  static double _bearing(LL a, LL b) {
    final p1 = a.a * math.pi / 180, p2 = b.a * math.pi / 180, dl = (b.o - a.o) * math.pi / 180;
    final y = math.sin(dl) * math.cos(p2);
    final x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl);
    return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
  }

  static LL? _pos(Map m) {
    final g = m['computed_geometry'] ?? m['geometry'];
    if (g is! Map || g['coordinates'] is! List) return null;
    final c = g['coordinates'] as List;
    if (c.length < 2 || c[0] is! num || c[1] is! num) return null;
    return LL((c[1] as num).toDouble(), (c[0] as num).toDouble());
  }

  /// The best picture close to [p]: near the place, panoramas preferred, normal photos facing the place.
  static Future<StreetShot?> near(LL p) async {
    if (!on) return null;
    for (final r in [.0015, .004]) {
      // ≈ 170 m around the place, then ≈ 450 m
      try {
        final u = Uri.parse('https://graph.mapillary.com/images'
            '?access_token=${Uri.encodeQueryComponent(token)}'
            '&fields=id,thumb_2048_url,computed_compass_angle,compass_angle,is_pano,computed_geometry,geometry'
            '&bbox=${p.o - r},${p.a - r},${p.o + r},${p.a + r}&limit=50');
        final res = await http.get(u).timeout(const Duration(seconds: 15));
        if (res.statusCode != 200) continue;
        final body = jsonDecode(res.body);
        final data = body is Map && body['data'] is List ? body['data'] as List : const [];
        final c = <({double score, String url, bool pano, double lookX})>[];
        for (final e in data) {
          if (e is! Map || e['thumb_2048_url'] is! String) continue;
          final q = _pos(e);
          if (q == null) continue;
          final pano = e['is_pano'] == true;
          final comp = (e['computed_compass_angle'] ?? e['compass_angle']);
          final ca = comp is num ? comp.toDouble() : 0.0;
          final d = havLL(q, p); // km
          final b = d < .005 ? ca : _bearing(q, p);
          var diff = ((b - ca) % 360 + 360) % 360;
          if (diff > 180) diff = 360 - diff;
          // normal photos must look roughly towards the place
          if (!pano && diff > 70) continue;
          final score = d * (pano ? .6 : 1.0) + (pano ? 0 : diff / 180 * .08);
          final lookX = ((.5 + (b - ca) / 360) % 1 + 1) % 1;
          c.add((score: score, url: e['thumb_2048_url'] as String, pano: pano, lookX: lookX));
        }
        c.sort((x, y) => x.score.compareTo(y.score));
        for (final best in c.take(3)) {
          try {
            final im = await http.get(Uri.parse(best.url)).timeout(const Duration(seconds: 20));
            if (im.statusCode == 200 && im.bodyBytes.length > 2000) {
              final s = StreetShot(im.bodyBytes, best.pano, best.lookX);
              await s.decode(); // check it is a real picture
              s.dispose();
              return s;
            }
          } catch (_) {}
        }
      } catch (_) {}
    }
    return null;
  }
}

class _Scene {
  final int stop; // index in trip.stops
  final double d; // seconds
  double r = 0; // map time when the place is reached
  double f = 0; // map time that passes during the scene (the pin's drop; the vehicle is still parked)
  double m0 = 0; // start of the scene in the 3D video
  StreetShot? shot;
  _Scene(this.stop, this.d);
}

class TripVideo3D extends TripVideo {
  final List<_Scene> scenes;
  late final double length; // whole 3D video, seconds
  ({_Scene sc, double e})? _cur; // the scene being drawn (camera override)
  late final List<Offset> _pipPts; // route in the mini-map, 0..1
  late final List<double> _pipS; // path position of each mini-map point
  late final Offset _pipO; // world → mini-map: (w - _pipO) / _pipSide
  late final double _pipSide;

  TripVideo3D._(super.trip, super.o, this.scenes) {
    var off = 0.0;
    for (final s in scenes) {
      s.r = reachT[s.stop];
      final dep = s.stop < legT.length ? legT[s.stop].$1 : double.infinity;
      s.f = math.max(0.0, math.min(math.min(.5, s.d), dep - s.r - 1e-3));
      s.m0 = s.r + off;
      off += s.d - s.f;
    }
    length = o.secs + off;
    _buildPip();
    _buildChase();
  }

  /// [o.secs] = the whole 3D video. Places get scenes of 1.8–3.2 s; when there are too many places for the
  /// length, scenes are given to places spread evenly over the trip (the others still drop their pin).
  factory TripVideo3D(VTrip trip, VOpts o) {
    final places = [
      for (var i = 0; i < trip.stops.length; i++)
        if (trip.stops[i].kind != 0 && !trip.stops[i].home) i
    ];
    final L = o.secs.toDouble();
    final m = math.max(1, places.length);
    final d = (L * .5 / m).clamp(1.8, 3.2);
    final k = math.min(places.length, (L * .55 / d).floor());
    final scenes = [for (var j = 0; j < k; j++) _Scene(places[((j + .5) * places.length / k).floor()], d)];
    final mo = VOpts()
      ..vehicle = o.vehicle
      ..map = o.map
      ..shape = o.shape
      ..fullHd = o.fullHd
      ..sound = o.sound
      ..secs = math.max(10, (L - k * d).round());
    return TripVideo3D._(trip, mo, scenes);
  }

  int get frames => (length * TripVideo.fps).round();
  int get streetCount => scenes.where((s) => s.shot != null).length;

  // =========================================================================================================
  // 🏙️ Street-level drive: near each place the camera comes down behind the vehicle (≈ 65° tilt, looking
  // ~45 m ahead), the road bends glide (smoothed heading-up bearing), 3D buildings stand along the road and the
  // sky shows above the horizon. Long highways stay on the 3D map (thousands of km of street-level pictures
  // would be far too much to download).
  // =========================================================================================================
  static const _chasePitch = 1.13; // ≈ 65°
  static const _chaseZ = 18.2;
  static const _farK = 7.0; // ground drawn up to 7 screen heights ahead, then haze + sky
  static const _fogCol = Color(0xFFCFE0EE);
  final List<({double t0, double t1, double s0, double s1, int leg, bool street, double m0, double m1})> _segs = [];
  final CityBuildings city = CityBuildings();
  Float64List? _sbT, _cbT; // street-mode amount, chase bearing (one value every 1/60 s)

  /// World units per metre at world y.
  double _wPerM(double wy) => 256 / (40075016.686 * math.cos(TripVideo._unw(Offset(128, wy)).a * math.pi / 180));

  double _sAtKm(double km) {
    if (km <= 0) return 0;
    if (km >= cumKm.last) return total;
    var lo = 0, hi = cumKm.length - 1;
    while (hi - lo > 1) {
      final m = (lo + hi) >> 1;
      if (cumKm[m] <= km) {
        lo = m;
      } else {
        hi = m;
      }
    }
    return _lerp(cum[lo], cum[hi], (km - cumKm[lo]) / math.max(1e-12, cumKm[hi] - cumKm[lo]));
  }

  /// Each leg = a 3D-map part (fast, the highway) + a street-level part (the last 0.8 km, or the whole leg
  /// when it is short, e.g. between places in a town). The car slows down into the street part smoothly.
  @override
  void _buildTimeline() {
    if (o.vehicle == 'plane') {
      super._buildTimeline();
      return;
    }
    final secs = o.secs.toDouble();
    tIntro = 1.6;
    tOutro = 2.8;
    tTravel = math.max(3.0, secs - tIntro - tOutro);
    final k = trip.stops.length - 1;
    final mids = math.max(0, k - 1);
    dwell = mids == 0 ? 0 : math.min(.4, tTravel * .12 / mids);
    final move = tTravel - dwell * mids;
    final ss = <double>[], stT = <double>[], hwW = <double>[];
    for (var i = 0; i < k; i++) {
      final s0 = trip.stops[i].s, s1 = trip.stops[i + 1].s;
      final km1 = kmAt(s1), lk = km1 - kmAt(s0);
      final st = lk <= 2.5 ? s0 : math.max(s0, _sAtKm(km1 - .8));
      final skm = km1 - kmAt(st);
      ss.add(st);
      stT.add(s1 - st <= 1e-12 ? 0 : (1.0 + .9 * skm).clamp(1.0, 2.8));
      final share = total > 0 ? (st - s0) / total : 0.0;
      hwW.add(st - s0 > 1e-12 ? math.pow(math.max(share, 1e-6), .7).toDouble() + .03 : 0);
    }
    final hwSum = hwW.fold<double>(0, (a, b) => a + b);
    var stSum = stT.fold<double>(0, (a, b) => a + b);
    // street parts: at most 55 % of the travel time (all of it when every leg is short)
    final cap = hwSum > 0 ? move * .55 : move;
    if (stSum > 0 && (stSum > cap || hwSum == 0)) {
      final f = cap / stSum;
      for (var i = 0; i < k; i++) {
        stT[i] *= f;
      }
      stSum = cap;
    }
    final hwMove = move - stSum;
    var t = tIntro;
    reachT.add(tIntro);
    for (var i = 0; i < k; i++) {
      final s0 = trip.stops[i].s, s1 = trip.stops[i + 1].s;
      final dh = hwSum > 0 ? hwMove * hwW[i] / hwSum : 0.0, ds = stT[i];
      final t0 = t;
      // speed where the highway part meets the street part (normalised Hermite tangents → no stop there)
      final v = ds > 0 ? (s1 - ss[i]) / ds * .9 : 0.0;
      if (dh > 0) {
        final m1 = ds > 0 ? math.min(2.5, v * dh / math.max(1e-12, ss[i] - s0)) : 0.0;
        _segs.add((t0: t, t1: t + dh, s0: s0, s1: ss[i], leg: i, street: false, m0: 0, m1: m1));
        t += dh;
      }
      if (ds > 0) {
        _segs.add((t0: t, t1: t + ds, s0: ss[i], s1: s1, leg: i, street: true, m0: dh > 0 ? .9 : 0, m1: 0));
        t += ds;
      }
      legT.add((t0, t, s0, s1));
      reachT.add(t);
      if (i < k - 1) t += dwell;
    }
    var b = Rect.fromPoints(P.first, P.first);
    for (final q in P) {
      b = b.expandToInclude(Rect.fromPoints(q, q));
    }
    over = _Cam(b.center, _fitZoom(b, W * .78, H * (W > H ? .62 : .55)));
  }

  static double _hermite(double x, double m0, double m1) {
    x = _clamp01(x);
    final x2 = x * x, x3 = x2 * x;
    return (-2 * x3 + 3 * x2) + m0 * (x3 - 2 * x2 + x) + m1 * (x3 - x2);
  }

  @override
  ({double s, int leg, double lp}) travel(double t) {
    if (_segs.isEmpty) return super.travel(t);
    if (t <= _segs.first.t0) return (s: 0.0, leg: -1, lp: 0.0);
    for (final g in _segs) {
      if (t < g.t1) {
        if (t < g.t0) return (s: g.s0, leg: -1, lp: 0.0); // pause at a place
        final f = _hermite((t - g.t0) / math.max(1e-6, g.t1 - g.t0), g.m0, g.m1);
        final s = _lerp(g.s0, g.s1, f);
        final l = legT[g.leg];
        return (s: s, leg: g.leg, lp: (s - l.$3) / math.max(1e-12, l.$4 - l.$3));
      }
    }
    return (s: total, leg: -1, lp: 0.0);
  }

  void _buildChase() {
    if (_segs.isEmpty) return;
    final n = _zoom.length;
    final sb = Float64List(n), cb = Float64List(n);
    for (var i = 0; i < n; i++) {
      final t = i / TripVideo._hz;
      var on = false;
      for (final g in _segs) {
        if (g.t0 > t) break;
        on = g.street; // the latest part started (stays on while parked at a place reached on the street)
      }
      // never during the opening fly-in or the closing fly-out
      final edge = _cubic((t - TripVideo.camIn0) / (camIn1 - TripVideo.camIn0)) * (1 - _cubic((t - tEnd + .3) / TripVideo.camOut));
      sb[i] = on ? edge : 0;
      cb[i] = _headV[i] + math.pi / 2; // heading-up
    }
    _smooth(sb, .3, TripVideo._hz);
    _smooth(cb, .45, TripVideo._hz); // the camera turns smoothly round corners
    // each street run: bring the bearing within ±180° of the map camera's, so it never spins
    var off = 0.0;
    for (var i = 0; i < n; i++) {
      if (sb[i] > .001 && (i == 0 || sb[i - 1] <= .001)) {
        off = 2 * math.pi * ((cb[i] - _bear[i]) / (2 * math.pi)).round();
      }
      cb[i] -= off;
    }
    _sbT = sb;
    _cbT = cb;
  }

  /// The street-level chase camera mixed into the map camera.
  _Cam _chase(_Cam c, double t) {
    final sbT = _sbT, cbT = _cbT;
    if (sbT == null || cbT == null) return c;
    final sb = _tab(sbT, t);
    if (sb <= .001) return c;
    final tr = travel(t);
    final p = at(tr.s).p;
    final h = _tab(_headV, t);
    final ahead = 45 * _wPerM(p.dy);
    final ch = _Cam(p + Offset(math.cos(h), math.sin(h)) * ahead, math.min(_chaseZ, o.vehicle == 'walk' ? 18.6 : _chaseZ),
        _chasePitch, _tab(cbT, t));
    return _mix(c, ch, _cubic(sb));
  }

  /// Steeper tilt than the map's: the vehicle sits lower and the lens gets a little wider.
  @override
  _View view(_Cam c) {
    if (c.pitch <= pitchMax + 1e-9) return super.view(c);
    final q = _clamp01((c.pitch - pitchMax) / (_chasePitch - pitchMax));
    final ys = H * _lerp(.10, .20, q), d = H * _lerp(1.3, 1.05, q);
    final m = Matrix4.translationValues(W / 2, H / 2 + ys, 0)
      ..multiply(Matrix4.identity()..setEntry(3, 2, 1 / d))
      ..multiply(Matrix4.rotationX(-c.pitch))
      ..multiply(Matrix4.rotationZ(-c.bearing))
      ..multiply(Matrix4.translationValues(-W / 2, -H / 2, 0));
    return _View(c, m.storage);
  }

  bool _street(_Cam c) => c.pitch >= .85;

  /// Flat direction that points up the screen (ahead), and the screen row where the drawn ground ends.
  Offset _ahead(_Cam c) => Offset(math.sin(c.bearing), -math.cos(c.bearing));
  double _fogY(_View v) => v.proj(Offset(W / 2, H / 2) + _ahead(v.c) * (H * _farK)).dy;

  /// Street level: map pictures in bands, sharp near the car and coarser towards the horizon (keeps the
  /// download small), up to the haze line.
  @override
  Iterable<(int, int, int)> _visible(_View v) sync* {
    final c = v.c;
    if (!_street(c)) {
      yield* super._visible(v);
      return;
    }
    final k = (math.pow(2, c.z) * S).toDouble();
    final ctr = Offset(W / 2, H / 2), dir = _ahead(c), far = H * _farK;
    double yAt(double d) => v.proj(ctr + dir * d).dy.clamp(-8.0, H + 8.0);
    final rows = [yAt(far), yAt(far * .42), yAt(far * .18), yAt(far * .07), H + 8.0];
    final m = v.m;
    for (var j = 0; j < 4; j++) {
      final yT = rows[j] - 2, yB = rows[j + 1];
      if (yB - yT < 1) continue;
      final q = <Offset>[];
      for (final s in [Offset(-8, yT), Offset(W + 8, yT), Offset(W + 8, yB), Offset(-8, yB)]) {
        final f = v.unproj(s);
        if (f != null) q.add(c.c + (f - ctr) / k);
      }
      if (q.length < 4) continue;
      final mid = v.unproj(Offset(W / 2, (yT + yB) / 2)) ?? ctr;
      final w = math.max(1.0, m[3] * mid.dx + m[7] * mid.dy + m[15]);
      final tz = (c.z - math.log(w) / math.ln2).round().clamp(1, 17);
      yield* _tilesIn(q, tz);
    }
  }

  Iterable<(int, int, int)> _tilesIn(List<Offset> world, int tz) sync* {
    final n = 1 << tz;
    final q = [for (final p in world) p * (n / 256)];
    var x0 = q[0].dx, x1 = x0, y0 = q[0].dy, y1 = y0;
    for (final p in q) {
      x0 = math.min(x0, p.dx);
      x1 = math.max(x1, p.dx);
      y0 = math.min(y0, p.dy);
      y1 = math.max(y1, p.dy);
    }
    var area = 0.0;
    for (var i = 0; i < q.length; i++) {
      final a = q[i], b = q[(i + 1) % q.length];
      area += a.dx * b.dy - b.dx * a.dy;
    }
    final sg = area >= 0 ? 1.0 : -1.0;
    for (var y = math.max(0, y0.floor()); y <= math.min(n - 1, y1.floor()); y++) {
      for (var x = x0.floor(); x <= x1.floor(); x++) {
        final p = Offset(x + .5, y + .5);
        var inside = true;
        for (var i = 0; i < q.length && inside; i++) {
          final a = q[i], e = q[(i + 1) % q.length] - a;
          final len = e.distance;
          if (len < 1e-9) continue;
          if ((e.dx * (p.dy - a.dy) - e.dy * (p.dx - a.dx)) * sg / len < -.75) inside = false;
        }
        if (inside) yield (tz, x, y);
      }
    }
  }

  /// Route (only the part near the car at street level), then — in screen space — sky and 3D buildings.
  @override
  void _drawRoute(Canvas cv, _Cam c, double s) {
    final street = _street(c);
    if (!street) {
      super._drawRoute(cv, c, s);
    } else {
      final k = (math.pow(2, c.z) * S).toDouble();
      final win = H * _farK / k;
      final sA = math.max(0.0, s - win), sB = math.min(total, s + win);
      cv.drawPath(_path(sA, sB, c), _st(7 * u, Colors.white.withValues(alpha: .45)));
      final sb = _sBack;
      final outEnd = sb == null ? s : math.min(s, sb);
      if (outEnd > sA) {
        final done = _path(sA, outEnd, c);
        final fade = sb == null || s <= sb ? 1.0 : .55;
        cv.drawPath(done, _st(28 * u, _routeCol.withValues(alpha: .45 * fade), blur: 10 * u));
        cv.drawPath(done, _st(17 * u, Color.fromRGBO(0, 0, 0, .8 * fade)));
        cv.drawPath(done, _st(10 * u, _routeCol.withValues(alpha: fade)));
      }
      if (sb != null && s > math.max(sb, sA)) {
        final back = _path(math.max(sb, sA), s, c);
        cv.drawPath(back, _st(26 * u, _backCol.withValues(alpha: .45), blur: 10 * u));
        cv.drawPath(back, _st(15 * u, const Color(0xCC000000)));
        cv.drawPath(back, _st(9 * u, _backCol));
      }
    }
    if (!street && (city.list.isEmpty || c.z < 15.3)) return;
    final v = view(c);
    final inv = Matrix4.tryInvert(Matrix4.fromFloat64List(Float64List.fromList(v.m)));
    if (inv == null) return;
    cv.save();
    cv.transform(inv.storage); // back to plain screen coordinates
    if (street) _sky(cv, v);
    _drawCity(cv, v);
    cv.restore();
  }

  void _sky(Canvas cv, _View v) {
    final a = _clamp01((v.c.pitch - .85) / .08);
    if (a <= 0) return;
    final yf = _fogY(v).clamp(0.0, H.toDouble());
    final bottom = math.min(H.toDouble(), yf + H * .10);
    if (bottom <= 0) return;
    final r = Rect.fromLTWH(0, 0, W.toDouble(), bottom);
    final f = yf / bottom;
    cv.drawRect(
        r,
        Paint()
          ..shader = ui.Gradient.linear(r.topCenter, r.bottomCenter, [
            Color.fromRGBO(111, 163, 216, a),
            _fogCol.withValues(alpha: a),
            _fogCol.withValues(alpha: a),
            _fogCol.withValues(alpha: 0),
          ], [
            0,
            f * .999,
            f,
            1
          ]));
  }

  static const _tones = [Color(0xFFE8E1D5), Color(0xFFDCD3C4), Color(0xFFEFEAE2), Color(0xFFD6CEC2), Color(0xFFE4DCCF)];

  /// Extruded buildings around the camera, far ones first (painter's order), drawn in one batch.
  void _drawCity(Canvas cv, _View v) {
    final c = v.c;
    if (city.list.isEmpty || c.z < 15.3) return;
    final m = v.m;
    final k = (math.pow(2, c.z) * S).toDouble();
    final hk = _wPerM(c.c.dy) * k; // screen px per metre (before tilt)
    final street = _street(c);
    final rad = street ? H * _farK / k * .7 : math.sqrt(W * W + H * H.toDouble()) / k * .9;
    final za = _clamp01((c.z - 15.3) / .8);
    final ctr = Offset(W / 2, H / 2);
    // candidates
    final cand = <(_Bld, double, double)>[]; // building, depth (w), distance
    for (final b in city.list) {
      final d = (b.c - c.c).distance;
      if (d - b.r > rad) continue;
      final g = (b.c - c.c) * k + ctr;
      final w = m[3] * g.dx + m[7] * g.dy + m[15];
      if (w <= .05) continue;
      final sx = (m[0] * g.dx + m[4] * g.dy + m[12]) / w, sy = (m[1] * g.dx + m[5] * g.dy + m[13]) / w;
      final rs = b.r * k / w;
      if (sx < -rs - W * .2 || sx > W * 1.2 + rs || sy < -H * .4 || sy > H * 1.3 + rs) continue;
      cand.add((b, w, d));
    }
    if (cand.isEmpty) return;
    cand.sort((a, b) => a.$3.compareTo(b.$3));
    if (cand.length > 2500) cand.removeRange(2500, cand.length);
    cand.sort((a, b) => b.$2.compareTo(a.$2)); // far → near
    final eye = c.c - _ahead(c) * (2.5 * H / k); // roughly where the camera is (for wall order)
    final pos = <Offset>[], col = <Color>[];
    Offset? p3(Offset wp, double hm) {
      final x = (wp.dx - c.c.dx) * k + W / 2, y = (wp.dy - c.c.dy) * k + H / 2, z = -hm * hk;
      final w = m[3] * x + m[7] * y + m[11] * z + m[15];
      if (w <= .02) return null;
      return Offset((m[0] * x + m[4] * y + m[8] * z + m[12]) / w, (m[1] * x + m[5] * y + m[9] * z + m[13]) / w);
    }

    const light = Offset(.6, -.8);
    for (final (b, _, d) in cand) {
      final n = b.pts.length;
      final g = List<Offset?>.filled(n, null), r = List<Offset?>.filled(n, null);
      var ok = true;
      for (var i = 0; i < n && ok; i++) {
        g[i] = p3(b.pts[i], b.h0);
        r[i] = p3(b.pts[i], b.h);
        ok = g[i] != null && r[i] != null;
      }
      if (!ok) continue;
      final fog = street ? _clamp01((d / rad - .45) / .55) : 0.0;
      final base = _tones[b.tone];
      Color tint(Color x) => Color.lerp(x, _fogCol, fog)!.withValues(alpha: za);
      // walls, farthest first
      final walls = List<int>.generate(n, (i) => i)
        ..sort((i, j) {
          final mi = (b.pts[i] + b.pts[(i + 1) % n]) / 2, mj = (b.pts[j] + b.pts[(j + 1) % n]) / 2;
          return (mj - eye).distance.compareTo((mi - eye).distance);
        });
      for (final i in walls) {
        final j = (i + 1) % n;
        final e = b.pts[j] - b.pts[i];
        final len = e.distance;
        if (len <= 0) continue;
        final nl = (e.dy * light.dx - e.dx * light.dy).abs() / len;
        final cc = tint(Color.lerp(Colors.black, base, .58 + .38 * nl)!);
        pos.addAll([g[i]!, g[j]!, r[j]!, g[i]!, r[j]!, r[i]!]);
        col.addAll([cc, cc, cc, cc, cc, cc]);
      }
      final rc = tint(Color.lerp(base, Colors.white, .3)!);
      for (var t = 0; t + 2 < b.tri.length; t += 3) {
        pos.addAll([r[b.tri[t]]!, r[b.tri[t + 1]]!, r[b.tri[t + 2]]!]);
        col.addAll([rc, rc, rc]);
      }
    }
    if (pos.isEmpty) return;
    cv.drawVertices(ui.Vertices(ui.VertexMode.triangles, pos, colors: col), BlendMode.dst, Paint());
  }

  /// Zoom-14 tiles to load buildings for: around the places with scenes and along the street-level parts.
  List<(int, int)> _cityTiles() {
    final out = <(int, int)>{};
    const n = 16384;
    void add(Offset w, int r) {
      final tx = (w.dx / 256 * n).floor(), ty = (w.dy / 256 * n).floor();
      for (var dx = -r; dx <= r; dx++) {
        for (var dy = -r; dy <= r; dy++) {
          out.add((tx + dx, ty + dy));
        }
      }
    }

    for (final s in scenes) {
      add(_w(trip.stops[s.stop].p), 1);
    }
    for (final g in _segs) {
      if (!g.street) continue;
      for (var j = 0; j <= 40; j++) {
        add(at(_lerp(g.s0, g.s1, j / 40)).p, 0);
      }
    }
    return out.take(60).toList();
  }

  // ---------------- time ----------------
  ({_Scene sc, double e})? _sceneAt(double t) {
    for (final s in scenes) {
      if (t < s.m0) return null;
      if (t < s.m0 + s.d) return (sc: s, e: t - s.m0);
    }
    return null;
  }

  /// 3D-video time → time on the map animation (frozen while a place's scene plays).
  double _mapT(double t) {
    var off = 0.0;
    for (final s in scenes) {
      if (t < s.m0) return t - off;
      if (t < s.m0 + s.d) return s.r + math.min(t - s.m0, s.f);
      off += s.d - s.f;
    }
    return t - off;
  }

  /// Map time → 3D-video time (scenes of places reached before then are added).
  double _master(double mt) {
    var off = 0.0;
    for (final s in scenes) {
      if (s.r < mt) off += s.d - s.f;
    }
    return mt + off;
  }

  // ---------------- camera ----------------
  @override
  _Cam cam(double t) {
    final c = _chase(super.cam(t), t);
    final s = _cur;
    if (s == null) return c;
    final sc = s.sc, e = s.e, d = sc.d;
    final pin = _w(trip.stops[sc.stop].p);
    final z = math.max(c.z, math.min(17.6, c.z + 2.4));
    if (sc.shot == null) {
      // 3D orbit around the place
      final g = math.min(_cubic(e / .6), _cubic((d - e) / .5));
      return _mix(c, _Cam(pin, z, .78, c.bearing + .7 * _cubic(e / d)), g);
    }
    // dive onto the pin, then (after the street picture) rise again
    final g = math.min(_cubic(e / .75), _cubic((d - e) / .55));
    return _mix(c, _Cam(pin, z, .78, c.bearing + .25 * g), g);
  }

  /// How much the street picture covers the map (0..1) at scene time [e].
  double _shotAlpha(_Scene sc, double e) =>
      sc.shot == null ? 0 : math.min(_cubic((e - .45) / .4), 1 - _cubic((e - (sc.d - .55)) / .45));

  // ---------------- drawing ----------------
  @override
  void paint(Canvas cv, double t) {
    final s = _sceneAt(t);
    final mt = _mapT(t);
    _cur = s;
    try {
      final a = s == null || s.sc.shot?.img == null ? 0.0 : _shotAlpha(s.sc, s.e);
      if (a < 1) super.paint(cv, mt);
      if (s != null && s.sc.shot == null) _scenePill(cv, s.sc, s.e, 1);
      if (s != null && a > 0 && s.sc.shot?.img != null) {
        cv.saveLayer(Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble()), Paint()..color = Color.fromRGBO(0, 0, 0, a));
        _drawShot(cv, s.sc, s.e);
        _shade(cv, 0);
        final topY = H * (W > H ? .11 : .09);
        _text(cv, trip.title, Offset(W / 2, topY), 40 * u);
        _pill(cv, _km(kmAt(trip.stops[s.sc.stop].s)), Offset(W / 2, topY + 62 * u), 26 * u);
        _pip(cv, trip.stops[s.sc.stop].s);
        _scenePill(cv, s.sc, s.e, 1);
        _text(cv, '📷 Mapillary · CC BY-SA', Offset(W - 150 * u, H - 28 * u), 18 * u, w: FontWeight.w500, alpha: .8);
        cv.restore();
      }
    } finally {
      _cur = null;
    }
  }

  /// The place's name at the bottom during its scene.
  void _scenePill(Canvas cv, _Scene sc, double e, double alpha) {
    final st = trip.stops[sc.stop];
    final a = _clamp01(e / .35) * _clamp01((sc.d - e) / .35) * alpha;
    _pill(cv, st.name, Offset(W / 2, H * (W > H ? .86 : .84)), 30 * u, alpha: a, badge: _stopCol(st), badgeTxt: _stopTxt(st));
  }

  void _drawShot(Canvas cv, _Scene sc, double e) {
    final shot = sc.shot!, im = shot.img!;
    final p = _clamp01(e / sc.d);
    final land = 1.12 - .12 * _outCubic((e - .45) / 1.0); // "lands" into the picture
    final pnt = Paint()..filterQuality = FilterQuality.high;
    cv.drawRect(Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble()), Paint()..color = Colors.black);
    cv.save();
    cv.translate(W / 2, H / 2);
    cv.scale(land);
    cv.translate(-W / 2, -H / 2);
    final iw = im.width.toDouble(), ih = im.height.toDouble();
    if (shot.pano) {
      // a ~100° window of the panorama, turning 40° past the place
      var sw = iw * 100 / 360, sh = sw * H / W;
      if (sh > ih * .92) {
        sh = ih * .92;
        sw = sh * W / H;
      }
      final cx = shot.lookX + (p - .5) * 40 / 360;
      var x0 = (cx * iw - sw / 2) % iw;
      if (x0 < 0) x0 += iw;
      final y0 = ih / 2 - sh / 2;
      if (x0 + sw <= iw) {
        cv.drawImageRect(im, Rect.fromLTWH(x0, y0, sw, sh), Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble()), pnt);
      } else {
        // the window crosses the panorama's seam: draw it in two parts
        final a = iw - x0, wa = W * a / sw;
        cv.drawImageRect(im, Rect.fromLTWH(x0, y0, a, sh), Rect.fromLTWH(0, 0, wa + .5, H.toDouble()), pnt);
        cv.drawImageRect(im, Rect.fromLTWH(0, y0, sw - a, sh), Rect.fromLTWH(wa, 0, W - wa, H.toDouble()), pnt);
      }
    } else {
      // photo: fill the frame, slow pan across it and a gentle zoom (Ken Burns)
      final k = math.max(W / iw, H / ih) * (1.04 + .1 * p);
      final dw = iw * k, dh = ih * k;
      final x = _lerp(0, W - dw, .3 + .4 * p), y = (H - dh) / 2;
      cv.drawImageRect(im, Rect.fromLTWH(0, 0, iw, ih), Rect.fromLTWH(x, y, dw, dh), pnt);
    }
    cv.restore();
  }

  void _buildPip() {
    final step = math.max(1, P.length ~/ 500);
    final pts = <Offset>[], ss = <double>[];
    for (var i = 0; i < P.length; i += step) {
      pts.add(P[i]);
      ss.add(cum[i]);
    }
    pts.add(P.last);
    ss.add(total);
    var b = Rect.fromPoints(pts.first, pts.first);
    for (final q in pts) {
      b = b.expandToInclude(Rect.fromPoints(q, q));
    }
    final side = math.max(b.width, b.height) * 1.15 + 1e-9;
    _pipO = b.center - Offset(side / 2, side / 2);
    _pipSide = side;
    _pipPts = [for (final q in pts) _pipFrom(q)];
    _pipS = ss;
  }

  /// Mini-map (picture in picture): the whole route, the part travelled and the car.
  void _pip(Canvas cv, double s) {
    final sz = 220 * u, m = 24 * u;
    final r = Rect.fromLTWH(W - m - sz, H * (W > H ? .11 : .09) + 105 * u, sz, sz);
    final rr = RRect.fromRectAndRadius(r, Radius.circular(18 * u));
    cv.drawRRect(rr.shift(Offset(0, 4 * u)),
        Paint()
          ..color = Colors.black.withValues(alpha: .35)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 8 * u));
    cv.drawRRect(rr, Paint()..color = const Color(0xD91B2A22));
    cv.drawRRect(
        rr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 * u
          ..color = Colors.white.withValues(alpha: .7));
    Offset at2(Offset q) => r.topLeft + Offset(q.dx * sz, q.dy * sz);
    final all = Path(), done = Path();
    var car = at2(_pipPts.first);
    for (var i = 0; i < _pipPts.length; i++) {
      final q = at2(_pipPts[i]);
      if (i == 0) {
        all.moveTo(q.dx, q.dy);
        done.moveTo(q.dx, q.dy);
      } else {
        all.lineTo(q.dx, q.dy);
        if (_pipS[i] <= s) {
          done.lineTo(q.dx, q.dy);
          car = q;
        }
      }
    }
    cv.drawPath(all, _st(4 * u, Colors.white.withValues(alpha: .45)));
    cv.drawPath(done, _st(5 * u, _routeCol));
    for (final st in trip.stops) {
      cv.drawCircle(at2(_pipFrom(_w(st.p))), 3.5 * u, Paint()..color = _stopCol(st));
    }
    cv.drawCircle(car, 9 * u, Paint()..color = Colors.white);
    cv.drawCircle(car, 6 * u, Paint()..color = const Color(0xFFE53935));
  }

  /// World point → mini-map 0..1.
  Offset _pipFrom(Offset w) => (w - _pipO) / _pipSide;

  // ---------------- making the video ----------------
  Set<String> _need(int f0, int f1) {
    final need = <String>{};
    for (var i = f0; i <= f1; i += 2) {
      final t = i / TripVideo.fps;
      final s = _sceneAt(t);
      if (s != null && _shotAlpha(s.sc, s.e) >= 1) continue; // only the street picture is visible
      _cur = s;
      try {
        for (final (z, x, y) in _visible(view(cam(_mapT(t))))) {
          final m = 1 << z;
          need.add(_Tiles.key(z, ((x % m) + m) % m, y));
        }
      } finally {
        _cur = null;
      }
    }
    return need;
  }

  /// Drops map pictures that are not needed any more (keeps the memory low on long videos).
  void _evict(Set<String> keep) {
    for (final k in tiles.img.keys.where((k) => !keep.contains(k)).toList()) {
      tiles.img.remove(k)?.dispose();
    }
  }

  Future<void> findStreetViews(void Function(double) prog, bool Function() cancelled) async {
    if (!StreetView.on || scenes.isEmpty) return;
    var done = 0, i = 0;
    Future<void> worker() async {
      while (i < scenes.length) {
        if (cancelled()) return;
        final s = scenes[i++];
        s.shot = await StreetView.near(trip.stops[s.stop].p);
        prog(++done / scenes.length);
      }
    }

    await Future.wait(List.generate(3, (_) => worker()));
  }

  Uint8List _audio(int frames) {
    final a = TripAudio(this);
    final n = TripAudio.rate ~/ TripVideo.fps * frames;
    final b = Float64List(n);
    a._music(b);
    a._whoosh(b, TripVideo.camIn0 - .15, camIn1 - TripVideo.camIn0 + .3, 11);
    for (var k = 0; k < scenes.length; k++) {
      a._whoosh(b, scenes[k].m0 - .05, .9, 31 + k); // dive into the place
    }
    a._whoosh(b, _master(tEnd) - .1, TripVideo.camOut + .3, 23);
    for (var i = 1; i < reachT.length; i++) {
      a._pop(b, _master(reachT[i]), i);
    }
    a._chime(b, _master(tEnd) + .9);
    final out = ByteData(n * 2);
    for (var i = 0; i < n; i++) {
      out.setInt16(i * 2, (TripVideo._tanh(b[i] * 1.1) * .92 * 32767).round(), Endian.little);
    }
    return out.buffer.asUint8List();
  }

  Future<String> make3d({
    required void Function(String msg, double p) onProgress,
    required bool Function() cancelled,
  }) async {
    final sink = createSink();
    try {
      onProgress('Finding street views…', 0);
      await findStreetViews((p) => onProgress('Finding street views…', p * .1), cancelled);
      if (cancelled()) throw VideoCancelled();
      onProgress('Loading 3D buildings…', .1);
      await city.load(_cityTiles(), cancelled, (p) => onProgress('Loading 3D buildings…', .1 + p * .04));
      if (cancelled()) throw VideoCancelled();
      final n = frames;
      Uint8List? pcm;
      if (o.sound) {
        onProgress('Adding music…', .14);
        await Future<void>.delayed(Duration.zero);
        pcm = _audio(n);
      }
      await sink.start(W, H, TripVideo.fps, o.bitrate(), audioRate: pcm != null ? TripAudio.rate : 0);
      final bpf = TripAudio.rate ~/ TripVideo.fps * 2;
      final rect = Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble());
      const chunk = 45; // 1.5 s of video: download its map pictures, draw it, drop what is not needed next
      for (var f0 = 0; f0 < n; f0 += chunk) {
        final f1 = math.min(n - 1, f0 + chunk - 1);
        onProgress('Making your 3D video…', .15 + .83 * f0 / n);
        final need = _need(f0, f1)..addAll(_need(f1, f1));
        _evict(need);
        await tiles.fetch(need, (_) {}, cancelled);
        // street pictures: decode the ones used in this part, free the ones already shown
        for (final s in scenes) {
          final a = s.m0 * TripVideo.fps, b = (s.m0 + s.d) * TripVideo.fps;
          if (s.shot == null) continue;
          if (b >= f0 && a <= f1) {
            await s.shot!.decode();
          } else if (b < f0) {
            s.shot!.dispose();
          }
        }
        for (var i = f0; i <= f1; i++) {
          if (cancelled()) {
            sink.cancel();
            throw VideoCancelled();
          }
          final rec = ui.PictureRecorder();
          paint(Canvas(rec, rect), i / TripVideo.fps);
          final pic = rec.endRecording();
          final img = await pic.toImage(W, H);
          pic.dispose();
          final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
          img.dispose();
          await sink.add(bd!.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes),
              pcm != null && sink.audioOn ? Uint8List.sublistView(pcm, i * bpf, (i + 1) * bpf) : null);
          if (i % 3 == 0) onProgress('Making your 3D video…', .15 + .83 * i / n);
        }
      }
      onProgress('Saving…', .99);
      final safe = trip.title.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');
      return await sink.finish('${safe.isEmpty ? 'trip' : safe}_3D_tour_guide.mp4');
    } finally {
      tiles.dispose();
      for (final s in scenes) {
        s.shot?.dispose();
      }
    }
  }

  /// Preview picture: the first place's scene (street picture when one is found, else the 3D orbit).
  Future<Uint8List?> poster3d(bool Function() cancelled) async {
    double t;
    final drive = _segs.where((g) => g.street && g.t1 - g.t0 > .6).toList();
    if (drive.isNotEmpty) {
      // a street-level moment with 3D buildings
      final g = drive.first;
      await city.load(_cityTiles().take(12), cancelled);
      if (cancelled()) return null;
      t = _master(_lerp(g.t0, g.t1, .6));
    } else if (scenes.isNotEmpty) {
      final s = scenes.first;
      s.shot = await StreetView.near(trip.stops[s.stop].p);
      if (cancelled()) return null;
      await s.shot?.decode();
      t = s.m0 + s.d * .55;
    } else {
      t = _master(tIntro + tTravel * .45);
    }
    final f = (t * TripVideo.fps).round();
    await tiles.fetch(_need(f, f), (_) {}, cancelled);
    if (cancelled()) return null;
    final rec = ui.PictureRecorder();
    paint(Canvas(rec, Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble())), t);
    final img = await rec.endRecording().toImage(W, H);
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    tiles.dispose();
    for (final s in scenes) {
      s.shot?.dispose();
    }
    return bd?.buffer.asUint8List();
  }
}
