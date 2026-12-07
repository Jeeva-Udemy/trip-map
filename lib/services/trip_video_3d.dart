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
    final c = super.cam(t);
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
      final n = frames;
      Uint8List? pcm;
      if (o.sound) {
        onProgress('Adding music…', .1);
        await Future<void>.delayed(Duration.zero);
        pcm = _audio(n);
      }
      await sink.start(W, H, TripVideo.fps, o.bitrate(), audioRate: pcm != null ? TripAudio.rate : 0);
      final bpf = TripAudio.rate ~/ TripVideo.fps * 2;
      final rect = Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble());
      const chunk = 45; // 1.5 s of video: download its map pictures, draw it, drop what is not needed next
      for (var f0 = 0; f0 < n; f0 += chunk) {
        final f1 = math.min(n - 1, f0 + chunk - 1);
        onProgress('Making your 3D video…', .12 + .86 * f0 / n);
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
          if (i % 3 == 0) onProgress('Making your 3D video…', .12 + .86 * i / n);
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
    if (scenes.isNotEmpty) {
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
