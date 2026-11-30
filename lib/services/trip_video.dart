import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../core/util.dart';
import 'video_sink.dart';

/// A place shown in the trip video. [s] = how far along the path (world units), set by [TripVideo].
class VStop {
  final String name;
  final LL p;
  final int kind; // 0 = start, 1 = stop on the way, 2 = last place
  double s = 0;
  int idx = 0;
  VStop(this.name, this.p, this.kind);
}

/// What the video shows: the path (in order) and the places along it.
class VTrip {
  final String title, sub;
  final List<List<LL>> legs; // legs[i] goes from stops[i] to stops[i+1]
  final List<VStop> stops;
  final double km, min;
  VTrip(this.title, this.sub, this.legs, this.stops, this.km, this.min);
}

class VOpts {
  String vehicle = 'car'; // car, bike, plane, walk
  String map = 'sat'; // sat, map
  int secs = 15;
  String shape = 'portrait'; // portrait 9:16 (Reels / Shorts / Status), square 1:1, landscape 16:9
  bool fullHd = false;

  (int, int) size() {
    final b = fullHd ? 1080 : 720, l = fullHd ? 1920 : 1280;
    return switch (shape) { 'square' => (b, b), 'landscape' => (l, b), _ => (b, l) };
  }

  int bitrate() => fullHd ? 10000000 : 6000000;
}

class VideoCancelled implements Exception {}

// ---------------------------------------------------------------------------------------------------------
// Web-Mercator helpers: "world" coordinates are pixels of a 256-px world at zoom 0.

Offset _w(LL p) {
  final s = math.sin(p.a.clamp(-85.0, 85.0) * math.pi / 180);
  return Offset((p.o + 180) / 360 * 256, (.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * 256);
}

double _ease(double t) => t <= 0 ? 0 : (t >= 1 ? 1 : t * t * (3 - 2 * t));
double _lerp(double a, double b, double t) => a + (b - a) * t;
double _clamp01(double t) => t < 0 ? 0 : (t > 1 ? 1 : t);

double _popScale(double t) {
  // quick "pop" in, with a little overshoot
  if (t <= 0) return 0;
  if (t >= 1) return 1;
  return 1 + math.sin(t * math.pi * 1.15) * .35 * (1 - t) - (1 - t) * (1 - t) * (1 - t);
}

class _Cam {
  final Offset c; // world centre
  final double z;
  const _Cam(this.c, this.z);
}

/// Map tiles (Esri, free) for the video, downloaded once before drawing.
class _Tiles {
  static const _e = 'https://server.arcgisonline.com/ArcGIS/rest/services/';
  final List<String> urls;
  final Map<String, ui.Image?> img = {};
  _Tiles(String map)
      : urls = map == 'map'
            ? ['${_e}World_Street_Map/MapServer/tile/{z}/{y}/{x}']
            : ['${_e}World_Imagery/MapServer/tile/{z}/{y}/{x}', '${_e}Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}'];

  static String key(int z, int x, int y) => '$z/$x/$y';

  Future<ui.Image?> _one(String u) async {
    try {
      final r = await http.get(Uri.parse(u)).timeout(const Duration(seconds: 20));
      if (r.statusCode != 200 || r.bodyBytes.length < 200) return null;
      final codec = await ui.instantiateImageCodec(r.bodyBytes);
      return (await codec.getNextFrame()).image;
    } catch (_) {
      return null;
    }
  }

  Future<ui.Image?> _tile(int z, int x, int y) async {
    final layers = await Future.wait(
        urls.map((u) => _one(u.replaceAll('{z}', '$z').replaceAll('{x}', '$x').replaceAll('{y}', '$y'))));
    if (layers.first == null) return null;
    if (layers.length == 1) return layers.first;
    // satellite photo + place names drawn on top → one picture
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    for (final l in layers) {
      if (l != null) c.drawImage(l, Offset.zero, Paint()..filterQuality = FilterQuality.medium);
    }
    final out = await rec.endRecording().toImage(256, 256);
    for (final l in layers) {
      l?.dispose();
    }
    return out;
  }

  Future<void> fetch(Set<String> need, void Function(double) prog, bool Function() cancelled) async {
    final todo = need.where((k) => !img.containsKey(k)).toList();
    var done = 0, i = 0;
    Future<void> worker() async {
      while (i < todo.length) {
        if (cancelled()) return;
        final k = todo[i++];
        final p = k.split('/').map(int.parse).toList();
        img[k] = await _tile(p[0], p[1], p[2]);
        done++;
        prog(todo.isEmpty ? 1 : done / todo.length);
      }
    }

    await Future.wait(List.generate(8, (_) => worker()));
  }

  void dispose() {
    for (final v in img.values) {
      v?.dispose();
    }
    img.clear();
  }
}

/// Makes a Travel-Animator-style video of a trip: the route draws itself on the map while a car / bike / plane
/// travels along it, places pop up as they are reached, then the camera zooms out to the whole trip with a summary.
class TripVideo {
  final VTrip trip;
  final VOpts o;
  final int W, H;
  static const fps = 30;
  late final double u = math.min(W, H) / 1080; // size unit (1 at 1080 px)
  late final double S = math.min(W, H) / 540; // map scale: tiles drawn 2x for sharp pictures
  late final _Tiles tiles = _Tiles(o.map);

  // the path in world units
  final List<Offset> P = [];
  final List<double> cum = []; // world-unit distance along P
  final List<double> cumKm = []; // real km along P
  double total = 0;

  // timeline
  late double tIntro, tTravel, tOutro, dwell;
  final List<(double t0, double t1, double s0, double s1)> legT = []; // time & path span of each leg
  final List<double> reachT = []; // when each stop is reached
  late _Cam over;
  late double zFollow;

  TripVideo(this.trip, this.o)
      : W = o.size().$1,
        H = o.size().$2 {
    _buildPath();
    _buildTimeline();
  }

  // ---------------- path ----------------
  List<LL> _arc(LL a, LL b) {
    // flight: a curved line (bezier in map space)
    final pa = _w(a), pb = _w(b);
    final d = pb - pa;
    final n = Offset(-d.dy, d.dx) * .22;
    final ctl = (pa + pb) / 2 + n;
    final out = <LL>[];
    for (var i = 0; i <= 80; i++) {
      final t = i / 80;
      final q = pa * ((1 - t) * (1 - t)) + ctl * (2 * (1 - t) * t) + pb * (t * t);
      out.add(_unw(q));
    }
    return out;
  }

  static LL _unw(Offset q) {
    final lon = q.dx / 256 * 360 - 180;
    final n = math.pi - 2 * math.pi * q.dy / 256;
    final lat = 180 / math.pi * math.atan(.5 * (math.exp(n) - math.exp(-n)));
    return LL(lat, lon);
  }

  void _buildPath() {
    final st = trip.stops;
    for (var i = 0; i < st.length; i++) {
      st[i].idx = i;
    }
    void addPt(LL p) {
      final w = _w(p);
      if (P.isNotEmpty) {
        final d = (w - P.last).distance;
        if (d < 1e-7) return;
        cum.add(cum.last + d);
        cumKm.add(cumKm.last + havLL(_unw(P.last), p));
      } else {
        cum.add(0);
        cumKm.add(0);
      }
      P.add(w);
    }

    addPt(st.first.p);
    st.first.s = 0;
    for (var i = 0; i < st.length - 1; i++) {
      var leg = i < trip.legs.length ? trip.legs[i] : <LL>[];
      if (o.vehicle == 'plane' || leg.length < 2) {
        leg = o.vehicle == 'plane' ? _arc(st[i].p, st[i + 1].p) : [st[i].p, st[i + 1].p];
      }
      // long roads: keep ~1500 points per leg at most
      final step = math.max(1, leg.length ~/ 1500);
      for (var j = 0; j < leg.length; j += step) {
        addPt(leg[j]);
      }
      addPt(st[i + 1].p);
      st[i + 1].s = cum.last;
    }
    total = cum.last;
    // show the real road length when known
    if (trip.km > 0 && cumKm.last > 0 && o.vehicle != 'plane') {
      final k = trip.km / cumKm.last;
      for (var i = 0; i < cumKm.length; i++) {
        cumKm[i] *= k;
      }
    }
  }

  ({Offset p, int i}) at(double s) {
    if (s <= 0) return (p: P.first, i: 0);
    if (s >= total) return (p: P.last, i: P.length - 1);
    var lo = 0, hi = cum.length - 1;
    while (hi - lo > 1) {
      final m = (lo + hi) >> 1;
      if (cum[m] <= s) {
        lo = m;
      } else {
        hi = m;
      }
    }
    final f = (s - cum[lo]) / math.max(1e-12, cum[hi] - cum[lo]);
    return (p: Offset.lerp(P[lo], P[hi], f)!, i: lo);
  }

  double kmAt(double s) {
    final r = at(s);
    final i = r.i;
    if (i >= cum.length - 1) return cumKm.last;
    final f = (s - cum[i]) / math.max(1e-12, cum[i + 1] - cum[i]);
    return _lerp(cumKm[i], cumKm[i + 1], _clamp01(f));
  }

  // ---------------- timeline & camera ----------------
  double _fitZoom(Rect b, double fw, double fh) {
    final zw = b.width <= 0 ? 20.0 : math.log(fw / S / b.width) / math.ln2;
    final zh = b.height <= 0 ? 20.0 : math.log(fh / S / b.height) / math.ln2;
    return math.min(zw, zh).clamp(2.0, 15.0);
  }

  void _buildTimeline() {
    final secs = o.secs.toDouble();
    tIntro = 1.6;
    tOutro = 2.8;
    tTravel = math.max(3.0, secs - tIntro - tOutro);
    final k = trip.stops.length - 1; // legs
    final mids = math.max(0, k - 1);
    dwell = mids == 0 ? 0 : math.min(.8, tTravel * .3 / mids);
    final move = tTravel - dwell * mids;
    var t = tIntro;
    reachT.add(tIntro);
    for (var i = 0; i < k; i++) {
      final s0 = trip.stops[i].s, s1 = trip.stops[i + 1].s;
      final share = total > 0 ? (s1 - s0) / total : 1 / k;
      final d = move * (.65 * share + .35 / k);
      legT.add((t, t + d, s0, s1));
      t += d;
      reachT.add(t);
      if (i < k - 1) t += dwell;
    }
    // whole trip in view, leaving room for the texts at the top and bottom
    var b = Rect.fromPoints(P.first, P.first);
    for (final q in P) {
      b = b.expandToInclude(Rect.fromPoints(q, q));
    }
    over = _Cam(b.center, _fitZoom(b, W * .78, H * (W > H ? .62 : .55)));
    // follow zoom: closer than the overview, so the road / landscape is visible
    final gain = o.vehicle == 'plane' ? 1.4 : 2.4;
    zFollow = math.min(over.z + gain, o.vehicle == 'walk' ? 16.0 : 14.5);
    if (zFollow < over.z + .6) zFollow = over.z + .6;
  }

  /// Position along the path (world units) at time t, plus the leg (or -1) being travelled.
  ({double s, int leg, double lp}) travel(double t) {
    if (legT.isEmpty) return (s: 0.0, leg: -1, lp: 0.0);
    if (t <= legT.first.$1) return (s: 0.0, leg: -1, lp: 0.0);
    for (var i = 0; i < legT.length; i++) {
      final l = legT[i];
      if (t < l.$2) {
        final f = _ease((t - l.$1) / math.max(1e-6, l.$2 - l.$1));
        return (s: _lerp(l.$3, l.$4, f), leg: i, lp: f);
      }
      if (i + 1 < legT.length && t < legT[i + 1].$1) return (s: l.$4, leg: -1, lp: 0.0); // pause at a place
    }
    return (s: total, leg: -1, lp: 0.0);
  }

  Offset _smoothCenter(double s) {
    // average the path around the vehicle so the camera glides instead of shaking on every bend
    final span = W / S / math.pow(2, zFollow) * .35;
    var acc = Offset.zero;
    const n = 9;
    for (var i = 0; i < n; i++) {
      acc += at(s + span * (i / (n - 1) - .5)).p;
    }
    return acc / n.toDouble();
  }

  _Cam cam(double t) {
    final tr = travel(t);
    final tEnd = tIntro + tTravel;
    if (t < tIntro) return _Cam(over.c, over.z + .25 * _ease(t / tIntro));
    final fc = _smoothCenter(tr.s);
    final fz = o.vehicle == 'plane' && tr.leg >= 0 ? zFollow - .7 * math.sin(math.pi * tr.lp) : zFollow;
    if (t < tIntro + 1.0) {
      final f = _ease((t - tIntro) / 1.0);
      return _Cam(Offset.lerp(over.c, fc, f)!, _lerp(over.z + .25, fz, f));
    }
    if (t < tEnd) return _Cam(fc, fz);
    final f = _ease((t - tEnd) / 1.4);
    return _Cam(Offset.lerp(_smoothCenter(total), over.c, f)!, _lerp(zFollow, over.z, f));
  }

  Offset toScreen(Offset w, _Cam c) {
    final k = math.pow(2, c.z) * S;
    return Offset((w.dx - c.c.dx) * k + W / 2, (w.dy - c.c.dy) * k + H / 2);
  }

  int _tz(double z) => z.round().clamp(1, 16);

  Iterable<(int, int, int)> _visible(_Cam c) sync* {
    final tz = _tz(c.z);
    final n = 1 << tz;
    final k = math.pow(2, c.z - tz) * S; // screen px per tile-level px
    final cx = c.c.dx * n, cy = c.c.dy * n;
    final hw = W / 2 / k, hh = H / 2 / k;
    final x0 = ((cx - hw) / 256).floor(), x1 = ((cx + hw) / 256).floor();
    final y0 = math.max(0, ((cy - hh) / 256).floor()), y1 = math.min(n - 1, ((cy + hh) / 256).floor());
    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        yield (tz, x, y);
      }
    }
  }

  Set<String> neededTiles() {
    final need = <String>{};
    final n = (o.secs * fps).round();
    for (var i = 0; i < n; i += 2) {
      for (final (z, x, y) in _visible(cam(i / fps))) {
        final m = 1 << z;
        need.add(_Tiles.key(z, ((x % m) + m) % m, y));
      }
    }
    return need;
  }

  // ---------------- drawing ----------------
  void _drawTiles(Canvas cv, _Cam c) {
    final pnt = Paint()..filterQuality = FilterQuality.medium;
    for (final (z, x, y) in _visible(c)) {
      final m = 1 << z;
      final xx = ((x % m) + m) % m;
      // screen rectangle of this tile
      final tl = toScreen(Offset(x * 256 / m, y * 256 / m), c);
      final br = toScreen(Offset((x + 1) * 256 / m, (y + 1) * 256 / m), c);
      final dst = Rect.fromPoints(tl, br).inflate(.6);
      // the tile, or a part of a lower-zoom tile when it couldn't be downloaded
      for (var up = 0; up <= 6 && z - up >= 0; up++) {
        final pz = z - up, f = 1 << up;
        final img = tiles.img[_Tiles.key(pz, xx ~/ f, y ~/ f)];
        if (img == null) continue;
        final sz = 256 / f;
        final src = Rect.fromLTWH((xx % f) * sz, (y % f) * sz, sz, sz);
        cv.drawImageRect(img, src, dst, pnt);
        break;
      }
    }
  }

  Path _path(double s0, double s1, _Cam c) {
    final p = Path();
    final a = at(s0), b = at(s1);
    var last = toScreen(a.p, c);
    p.moveTo(last.dx, last.dy);
    for (var i = a.i + 1; i <= b.i && i < P.length; i++) {
      final q = toScreen(P[i], c);
      if ((q - last).distanceSquared < 2.5) continue; // skip points closer than ~1.5 px
      p.lineTo(q.dx, q.dy);
      last = q;
    }
    final e = toScreen(b.p, c);
    p.lineTo(e.dx, e.dy);
    return p;
  }

  Color get _routeCol => o.map == 'map' ? const Color(0xFF1A73E8) : const Color(0xFFFFC928);

  void _drawRoute(Canvas cv, _Cam c, double s) {
    final all = _path(0, total, c);
    cv.drawPath(
        all,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7 * u
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = Colors.white.withValues(alpha: .45));
    if (s <= 0) return;
    final done = _path(0, s, c);
    Paint st(double w, Color col, {double blur = 0}) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = col
      ..maskFilter = blur > 0 ? MaskFilter.blur(BlurStyle.normal, blur) : null;
    cv.drawPath(done, st(26 * u, _routeCol.withValues(alpha: .45), blur: 9 * u)); // glow
    cv.drawPath(done, st(15 * u, const Color(0xCC000000)));
    cv.drawPath(done, st(10 * u, _routeCol));
  }

  void _text(Canvas cv, String s, Offset center, double size,
      {FontWeight w = FontWeight.w700, Color color = Colors.white, double? maxW, double alpha = 1, bool shadow = true}) {
    if (alpha <= 0 || s.isEmpty) return;
    final tp = TextPainter(
      text: TextSpan(
          text: s,
          style: TextStyle(
              fontSize: size,
              fontWeight: w,
              color: color.withValues(alpha: alpha),
              height: 1.15,
              shadows: shadow ? [Shadow(blurRadius: size * .3, color: Colors.black.withValues(alpha: .7 * alpha))] : null)),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
      maxLines: 2,
      ellipsis: '…',
    )..layout(maxWidth: maxW ?? W * .86);
    tp.paint(cv, center - Offset(tp.width / 2, tp.height / 2));
  }

  /// Rounded label with an optional coloured badge on the left.
  void _pill(Canvas cv, String s, Offset center, double size, {double alpha = 1, Color? badge, String badgeTxt = ''}) {
    if (alpha <= 0) return;
    final tp = TextPainter(
      text: TextSpan(
          text: s,
          style: TextStyle(fontSize: size, fontWeight: FontWeight.w700, color: const Color(0xFF18221C).withValues(alpha: alpha))),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: W * .72);
    final bw = badge != null ? size * 1.6 : 0.0;
    final w = tp.width + size * 1.4 + bw, h = size * 2.1;
    final r = RRect.fromRectAndRadius(Rect.fromCenter(center: center, width: w, height: h), Radius.circular(h / 2));
    cv.drawRRect(r.shift(Offset(0, 4 * u)),
        Paint()
          ..color = Colors.black.withValues(alpha: .35 * alpha)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 8 * u));
    cv.drawRRect(r, Paint()..color = Colors.white.withValues(alpha: .96 * alpha));
    final left = center.dx - w / 2 + size * .7;
    if (badge != null) {
      final bc = Offset(left + size * .55, center.dy);
      cv.drawCircle(bc, size * .72, Paint()..color = badge.withValues(alpha: alpha));
      _text(cv, badgeTxt, bc, size * .8, alpha: alpha, shadow: false);
    }
    tp.paint(cv, Offset(left + bw, center.dy - tp.height / 2));
  }

  Color _stopCol(VStop st) =>
      st.kind == 0 ? const Color(0xFF1F8A55) : (st.kind == 2 ? const Color(0xFFE2493E) : const Color(0xFF1A73E8));
  String _stopTxt(VStop st) => st.kind == 0 ? 'S' : '${st.idx}';

  void _drawStops(Canvas cv, _Cam c, double t) {
    for (final st in trip.stops) {
      final p = toScreen(_w(st.p), c);
      final rt = reachT[st.idx];
      if (t < rt) {
        cv.drawCircle(p, 8 * u, Paint()..color = Colors.white.withValues(alpha: .85));
        cv.drawCircle(p, 4.5 * u, Paint()..color = _stopCol(st).withValues(alpha: .85));
        continue;
      }
      final k = _popScale(_clamp01((t - rt) / .45));
      final r = 24 * u * k;
      if (r <= 0) continue;
      // a pin: circle on a short stem
      cv.drawCircle(p + Offset(0, 3 * u), r + 6 * u,
          Paint()
            ..color = Colors.black.withValues(alpha: .35)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, 6 * u));
      cv.drawCircle(p, r + 5 * u, Paint()..color = Colors.white);
      cv.drawCircle(p, r, Paint()..color = _stopCol(st));
      _text(cv, _stopTxt(st), p, 22 * u * k, shadow: false);
    }
  }

  void _drawVehicle(Canvas cv, _Cam c, double t) {
    final tr = travel(t);
    final s = tr.s;
    final p = toScreen(at(s).p, c);
    // direction: from a little behind to a little ahead (on screen), so it turns smoothly on bends
    final d = 18 / (math.pow(2, c.z) * S);
    final a = toScreen(at(s - d).p, c), b = toScreen(at(math.max(s + d, s + 1e-9)).p, c);
    var ang = (b - a).distance > .01 ? math.atan2(b.dy - a.dy, b.dx - a.dx) + math.pi / 2 : _lastAng;
    if (s >= total) ang = _lastAng;
    _lastAng = ang;
    final lift = o.vehicle == 'plane' && tr.leg >= 0 ? math.sin(math.pi * tr.lp) : 0.0;
    final sc = u * (1 + .45 * lift);
    cv.save();
    cv.translate(p.dx, p.dy);
    // shadow on the ground (further away when the plane is high up)
    cv.save();
    cv.translate(10 * u + 40 * u * lift, 14 * u + 50 * u * lift);
    cv.rotate(o.vehicle == 'walk' ? 0 : ang);
    final sh = Paint()
      ..color = Colors.black.withValues(alpha: .38 - .15 * lift)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, (6 + 10 * lift) * u);
    if (o.vehicle == 'plane') {
      cv.drawPath(_planePath(sc), sh);
    } else {
      cv.drawOval(Rect.fromCenter(center: Offset.zero, width: 40 * sc, height: 70 * sc), sh);
    }
    cv.restore();
    if (o.vehicle != 'walk') cv.rotate(ang);
    switch (o.vehicle) {
      case 'plane':
        _plane(cv, sc);
      case 'bike':
        _bike(cv, sc);
      case 'walk':
        _walker(cv, sc);
      default:
        _car(cv, sc);
    }
    cv.restore();
  }

  double _lastAng = 0;

  // Vehicles are drawn pointing up (north); the canvas is rotated to the direction of travel.
  void _car(Canvas cv, double k) {
    final body = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: 38 * k, height: 72 * k), Radius.circular(12 * k));
    cv.drawRRect(body, Paint()..color = const Color(0xFFE53935));
    cv.drawRRect(body, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5 * k
      ..color = const Color(0xFF8E1B18));
    final glass = Paint()..color = const Color(0xFF1C2A36);
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(-15 * k, -22 * k, 30 * k, 13 * k), Radius.circular(4 * k)), glass); // windscreen
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(-14 * k, 17 * k, 28 * k, 9 * k), Radius.circular(3 * k)), glass); // rear window
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(-14 * k, -8 * k, 28 * k, 24 * k), Radius.circular(5 * k)),
        Paint()..color = const Color(0xFFF2605A)); // roof
    final light = Paint()..color = const Color(0xFFFFF3B0);
    cv.drawCircle(Offset(-12 * k, -33 * k), 3.5 * k, light);
    cv.drawCircle(Offset(12 * k, -33 * k), 3.5 * k, light);
  }

  void _bike(Canvas cv, double k) {
    final tyre = Paint()..color = const Color(0xFF1E1E1E);
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(0, -24 * k), width: 9 * k, height: 20 * k), Radius.circular(4 * k)), tyre);
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(0, 24 * k), width: 10 * k, height: 22 * k), Radius.circular(4 * k)), tyre);
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: 18 * k, height: 44 * k), Radius.circular(8 * k)),
        Paint()..color = const Color(0xFF1A73E8));
    cv.drawLine(Offset(-17 * k, -16 * k), Offset(17 * k, -16 * k), Paint()
      ..strokeWidth = 4 * k
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xFF333333)); // handlebar
    cv.drawCircle(Offset(0, 2 * k), 10 * k, Paint()..color = const Color(0xFFFFC928)); // rider's helmet
    cv.drawCircle(Offset(0, 2 * k), 10 * k, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 * k
      ..color = Colors.white);
  }

  Path _planePath(double k) => Path()
    ..moveTo(0, -40 * k)
    ..quadraticBezierTo(6 * k, -34 * k, 6 * k, -20 * k)
    ..lineTo(6 * k, -8 * k)
    ..lineTo(42 * k, 8 * k)
    ..lineTo(42 * k, 15 * k)
    ..lineTo(6 * k, 8 * k)
    ..lineTo(5 * k, 26 * k)
    ..lineTo(17 * k, 34 * k)
    ..lineTo(17 * k, 39 * k)
    ..lineTo(0, 35 * k)
    ..lineTo(-17 * k, 39 * k)
    ..lineTo(-17 * k, 34 * k)
    ..lineTo(-5 * k, 26 * k)
    ..lineTo(-6 * k, 8 * k)
    ..lineTo(-42 * k, 15 * k)
    ..lineTo(-42 * k, 8 * k)
    ..lineTo(-6 * k, -8 * k)
    ..lineTo(-6 * k, -20 * k)
    ..quadraticBezierTo(-6 * k, -34 * k, 0, -40 * k)
    ..close();

  void _plane(Canvas cv, double k) {
    final p = _planePath(k);
    cv.drawPath(p, Paint()..color = Colors.white);
    cv.drawPath(p, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 * k
      ..color = const Color(0xFF5D6A75));
    cv.drawLine(Offset(0, -30 * k), Offset(0, 22 * k), Paint()
      ..strokeWidth = 3 * k
      ..color = const Color(0xFF1A73E8));
  }

  void _walker(Canvas cv, double k) {
    cv.drawCircle(Offset.zero, 24 * k, Paint()..color = Colors.white);
    cv.drawCircle(Offset.zero, 19 * k, Paint()..color = const Color(0xFF1F8A55));
    final w = Paint()
      ..color = Colors.white
      ..strokeWidth = 4 * k
      ..strokeCap = StrokeCap.round;
    cv.drawCircle(Offset(1 * k, -11 * k), 4 * k, w);
    cv.drawLine(Offset(0, -6 * k), Offset(-2 * k, 5 * k), w);
    cv.drawLine(Offset(-2 * k, 5 * k), Offset(-8 * k, 13 * k), w);
    cv.drawLine(Offset(-2 * k, 5 * k), Offset(5 * k, 13 * k), w);
    cv.drawLine(Offset(-1 * k, -3 * k), Offset(8 * k, 2 * k), w);
    cv.drawLine(Offset(-1 * k, -3 * k), Offset(-9 * k, 0), w);
  }

  void _shade(Canvas cv) {
    final top = Rect.fromLTWH(0, 0, W.toDouble(), H * .26);
    cv.drawRect(
        top,
        Paint()
          ..shader = ui.Gradient.linear(top.topCenter, top.bottomCenter, [const Color(0x99000000), const Color(0x00000000)]));
    final bot = Rect.fromLTWH(0, H * .74, W.toDouble(), H * .26);
    cv.drawRect(
        bot,
        Paint()
          ..shader = ui.Gradient.linear(bot.bottomCenter, bot.topCenter, [const Color(0x99000000), const Color(0x00000000)]));
  }

  String _hm(double m) {
    if (m <= 0) return '';
    final h = m ~/ 60, mm = (m % 60).round();
    return h > 0 ? '$h h${mm > 0 ? ' $mm min' : ''}' : '$mm min';
  }

  String _km(double k) => k >= 100 ? '${k.round()} km' : '${k.toStringAsFixed(1)} km';

  void paint(Canvas cv, double t) {
    final c = cam(t);
    cv.drawRect(Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble()), Paint()..color = const Color(0xFF1B2A22));
    _drawTiles(cv, c);
    final tr = travel(t);
    _drawRoute(cv, c, tr.s);
    _drawStops(cv, c, t);
    if (t >= tIntro - .3) _drawVehicle(cv, c, t);
    _shade(cv);

    final tEnd = tIntro + tTravel;
    final topY = H * (W > H ? .11 : .09);
    // intro: big title
    final ia = t < tIntro + .6 ? _clamp01(t / .5) * _clamp01((tIntro + .6 - t) / .5) : 0.0;
    _text(cv, trip.title, Offset(W / 2, H * .40), 66 * u, alpha: ia);
    _text(cv, trip.sub, Offset(W / 2, H * .40 + 80 * u), 34 * u, w: FontWeight.w500, alpha: ia);
    // while travelling: small title at the top + distance counter + the place just reached
    final ta = t > tIntro ? _clamp01((t - tIntro) / .5) * _clamp01((tEnd + .4 - t) / .4) : 0.0;
    _text(cv, trip.title, Offset(W / 2, topY), 40 * u, alpha: ta);
    if (ta > 0) {
      final km = kmAt(tr.s);
      _pill(cv, _km(km), Offset(W / 2, topY + 62 * u), 26 * u, alpha: ta);
      // label of the latest place reached (shown for 2.2 s)
      for (var i = trip.stops.length - 1; i >= 0; i--) {
        final rt = reachT[i];
        if (t >= rt && t < rt + 2.2) {
          final la = _clamp01((t - rt) / .3) * _clamp01((rt + 2.2 - t) / .4);
          final st = trip.stops[i];
          _pill(cv, st.name, Offset(W / 2, H * (W > H ? .86 : .84)), 30 * u,
              alpha: la * ta, badge: _stopCol(st), badgeTxt: _stopTxt(st));
          break;
        }
      }
    }
    // outro: summary
    final oa = _clamp01((t - tEnd - .9) / .6);
    if (oa > 0) {
      _text(cv, trip.title, Offset(W / 2, topY + 6 * u), 52 * u, alpha: oa);
      final places = trip.stops.length - 1;
      final parts = [
        _km(trip.km > 0 && o.vehicle != 'plane' ? trip.km : cumKm.last),
        if (o.vehicle != 'plane' && trip.min > 0) _hm(trip.min),
        '$places place${places == 1 ? '' : 's'}',
      ];
      _pill(cv, parts.join('  ·  '), Offset(W / 2, topY + 80 * u), 28 * u, alpha: oa);
      _text(cv, 'Made with Tour Guide', Offset(W / 2, H - 70 * u), 26 * u, w: FontWeight.w600, alpha: oa * .9);
    }
  }

  // ---------------- making the video ----------------
  Future<String> make({
    required void Function(String msg, double p) onProgress,
    required bool Function() cancelled,
  }) async {
    final sink = createSink();
    try {
      onProgress('Downloading the map…', 0);
      final need = neededTiles();
      await tiles.fetch(need, (p) => onProgress('Downloading the map…', p * .3), cancelled);
      if (cancelled()) throw VideoCancelled();
      final n = (o.secs * fps).round();
      await sink.start(W, H, fps, o.bitrate());
      final rect = Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble());
      for (var i = 0; i < n; i++) {
        if (cancelled()) {
          sink.cancel();
          throw VideoCancelled();
        }
        final rec = ui.PictureRecorder();
        paint(Canvas(rec, rect), i / fps);
        final pic = rec.endRecording();
        final img = await pic.toImage(W, H);
        pic.dispose();
        final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        img.dispose();
        await sink.add(bd!.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes));
        if (i % 3 == 0) onProgress('Making your video…', .3 + .68 * i / n);
      }
      onProgress('Saving…', .99);
      final safe = trip.title.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');
      return await sink.finish('${safe.isEmpty ? 'trip' : safe}_tour_guide.mp4');
    } finally {
      tiles.dispose();
    }
  }

  /// One still picture (for the preview in the options sheet).
  Future<Uint8List?> poster(double t, bool Function() cancelled) async {
    final c = cam(t);
    final need = <String>{};
    for (final (z, x, y) in _visible(c)) {
      final m = 1 << z;
      need.add(_Tiles.key(z, ((x % m) + m) % m, y));
    }
    await tiles.fetch(need, (_) {}, cancelled);
    if (cancelled()) return null;
    final rec = ui.PictureRecorder();
    paint(Canvas(rec, Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble())), t);
    final img = await rec.endRecording().toImage(W, H);
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    tiles.dispose();
    return bd?.buffer.asUint8List();
  }
}
