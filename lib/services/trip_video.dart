import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../core/util.dart';
import 'gunzip.dart';
import 'video_sink.dart';

part 'trip_video_3d.dart'; // the separate "3D view" video (street views at the places)
part 'trip_video_city.dart'; // 3D buildings for the "3D view" video

/// A place shown in the trip video. [s] = how far along the path (world units), set by [TripVideo].
class VStop {
  final String name;
  final LL p;
  final int kind; // 0 = start, 1 = stop on the way, 2 = last place
  final bool home; // the end of the road back home (not counted as a place)
  double s = 0;
  int idx = 0;
  VStop(this.name, this.p, this.kind, {this.home = false});
}

/// What the video shows: the path (in order) and the places along it.
class VTrip {
  final String title, sub;
  final List<List<LL>> legs; // legs[i] goes from stops[i] to stops[i+1]
  final List<VStop> stops;
  final double km, min;
  VTrip(this.title, this.sub, this.legs, this.stops, this.km, this.min);

  /// Places counted in the intro, the outro and the sheet: everything except the start and the way back home.
  int get places => stops.where((s) => s.kind != 0 && !s.home).length;

  /// True when the last leg is the road back home.
  bool get hasReturn => stops.length > 2 && stops.last.home;
}

class VOpts {
  String vehicle = 'car'; // car, bike, plane, walk
  String map = 'sat'; // sat, map
  int secs = 15;
  String shape = 'portrait'; // portrait 9:16 (Reels / Shorts / Status), square 1:1, landscape 16:9
  bool fullHd = false;
  bool sound = true; // background music + whoosh / pop sound effects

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

double _lerp(double a, double b, double t) => a + (b - a) * t;
double _clamp01(double t) => t < 0 ? 0 : (t > 1 ? 1 : t);

/// Smoothstep: used for the vehicle's speed along each leg.
double _ease(double t) => t <= 0 ? 0 : (t >= 1 ? 1 : t * t * (3 - 2 * t));

/// easeInOutCubic: used for every camera move and text move.
double _cubic(double t) {
  t = _clamp01(t);
  return t < .5 ? 4 * t * t * t : 1 - math.pow(-2 * t + 2, 3).toDouble() / 2;
}

double _outCubic(double t) {
  final v = 1 - _clamp01(t);
  return 1 - v * v * v;
}

/// Pin "drop": 0.8 → 1.15 → 1.0 in 0.45 s.
double _bounce(double e) {
  const d = .45;
  if (e <= 0) return .8;
  if (e >= d) return 1;
  final p = e / d;
  return p < .45 ? _lerp(.8, 1.15, _outCubic(p / .45)) : _lerp(1.15, 1.0, _cubic((p - .45) / .55));
}

/// Smooths a list in both directions (no lag): [tau] = smoothing time in seconds, [hz] = samples per second.
void _smooth(Float64List a, double tau, double hz) {
  if (a.length < 2 || tau <= 0) return;
  final k = 1 - math.exp(-1 / (tau * hz));
  for (var i = 1; i < a.length; i++) {
    a[i] = a[i - 1] + k * (a[i] - a[i - 1]);
  }
  for (var i = a.length - 2; i >= 0; i--) {
    a[i] = a[i + 1] + k * (a[i] - a[i + 1]);
  }
}

class _Cam {
  final Offset c; // world centre
  final double z;
  final double pitch, bearing; // radians: 3D tilt of the map, and its rotation
  const _Cam(this.c, this.z, [this.pitch = 0, this.bearing = 0]);
}

/// The camera's 3D projection: flat map coordinates (as if seen from straight above) → the tilted screen.
class _View {
  final _Cam c;
  final Float64List m; // 4x4, column-major
  _View(this.c, this.m);

  Offset proj(Offset q) {
    final w = m[3] * q.dx + m[7] * q.dy + m[15];
    return Offset((m[0] * q.dx + m[4] * q.dy + m[12]) / w, (m[1] * q.dx + m[5] * q.dy + m[13]) / w);
  }

  /// Screen point → flat map point (the ground under that pixel).
  Offset? unproj(Offset s) {
    final a1 = m[0] - s.dx * m[3], b1 = m[4] - s.dx * m[7], c1 = s.dx * m[15] - m[12];
    final a2 = m[1] - s.dy * m[3], b2 = m[5] - s.dy * m[7], c2 = s.dy * m[15] - m[13];
    final det = a1 * b2 - a2 * b1;
    if (det.abs() < 1e-12) return null;
    return Offset((c1 * b2 - c2 * b1) / det, (a1 * c2 - a2 * c1) / det);
  }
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

    await Future.wait(List.generate(10, (_) => worker()));
  }

  void dispose() {
    for (final v in img.values) {
      v?.dispose();
    }
    img.clear();
  }
}

/// Makes a Travel-Animator / Relive-style video of a trip: the route draws itself on a tilted 3D map while a car /
/// bike / plane travels along it, the camera zooms in where places are close together and out on long roads,
/// places drop in as they are reached, then the camera glides out to the whole trip with a summary.
class TripVideo {
  final VTrip trip;
  final VOpts o;
  final int W, H;
  static const fps = 30;
  static const _hz = 60.0; // camera / heading tables: samples per second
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
  double get tEnd => tIntro + tTravel;
  static const camIn0 = 1.0; // the camera starts flying in from the overview
  late final double camIn1 = tIntro + .9; // … and is following the vehicle from here
  static const camOut = 1.6; // fly-out to the whole trip at the end

  // camera tables (one value every 1/60 s)
  late Float64List _zoom, _headV, _bear;
  late double pitchMax;

  TripVideo(this.trip, this.o)
      : W = o.size().$1,
        H = o.size().$2 {
    _buildPath();
    _buildTimeline();
    _buildCamera();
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

  // ---------------- timeline ----------------
  double _fitZoom(Rect b, double fw, double fh, {double maxZ = 15}) {
    final zw = b.width <= 0 ? 30.0 : math.log(fw / S / b.width) / math.ln2;
    final zh = b.height <= 0 ? 30.0 : math.log(fh / S / b.height) / math.ln2;
    return math.min(zw, zh).clamp(2.0, maxZ);
  }

  void _buildTimeline() {
    final secs = o.secs.toDouble();
    tIntro = 1.6;
    tOutro = 2.8;
    tTravel = math.max(3.0, secs - tIntro - tOutro);
    final k = trip.stops.length - 1; // legs
    final mids = math.max(0, k - 1);
    // short, snappy pauses at the places (clusters of close places don't drag)
    dwell = mids == 0 ? 0 : math.min(.45, tTravel * .14 / mids);
    final move = tTravel - dwell * mids;
    // time per leg grows with its length, but less than in proportion (power 0.7): long highways get enough
    // time to be seen, short hops between nearby places still get a moment each
    final wts = <double>[];
    for (var i = 0; i < k; i++) {
      final share = total > 0 ? (trip.stops[i + 1].s - trip.stops[i].s) / total : 1 / k;
      wts.add(math.pow(math.max(share, 1e-6), .7).toDouble() + .03);
    }
    final sum = wts.fold<double>(0, (a, b) => a + b);
    var t = tIntro;
    reachT.add(tIntro);
    for (var i = 0; i < k; i++) {
      final s0 = trip.stops[i].s, s1 = trip.stops[i + 1].s;
      final d = move * wts[i] / sum;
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

  // ---------------- camera ----------------
  double _tab(Float64List a, double t) {
    final x = (t * _hz).clamp(0.0, a.length - 1.0);
    final i = x.floor();
    if (i >= a.length - 1) return a.last;
    return _lerp(a[i], a[i + 1], x - i);
  }

  /// Pre-computes, for every 1/60 s: the follow zoom, the vehicle heading and the camera bearing.
  void _buildCamera() {
    final n = (o.secs * _hz).ceil() + 2;
    final zMax = switch (o.vehicle) { 'walk' => 16.5, 'plane' => 13.0, _ => 15.0 };
    final zMin = math.min(over.z + .4, zMax);
    pitchMax = switch (o.vehicle) { 'plane' => .44, 'walk' => .52, _ => .62 }; // ≈ 25°, 30°, 35°

    // 1) dynamic zoom: fit the stretch of road travelled in the next/previous 0.6 s. Where places are close
    //    together (slow progress) this zooms in so each pin has room; on long highways it zooms out.
    _zoom = Float64List(n);
    final fw = W * .62, fh = H * (W > H ? .50 : .42);
    for (var i = 0; i < n; i++) {
      final tc = (i / _hz).clamp(tIntro, tEnd);
      final sA = travel(tc - .6).s, sB = travel(tc + .6).s;
      var b = Rect.fromCenter(center: at(sA).p, width: 0, height: 0);
      for (var j = 1; j <= 20; j++) {
        final q = at(_lerp(sA, sB, j / 20)).p;
        b = b.expandToInclude(Rect.fromCenter(center: q, width: 0, height: 0));
      }
      // keep the neighbouring places in the picture as well
      for (final st in trip.stops) {
        if (st.s >= sA - 1e-12 && st.s <= sB + 1e-12) {
          final q = _w(st.p);
          b = b.expandToInclude(Rect.fromCenter(center: q, width: 0, height: 0));
        }
      }
      _zoom[i] = _fitZoom(b, fw, fh, maxZ: zMax).clamp(zMin, zMax);
    }
    _smooth(_zoom, .55, _hz);

    // 2) vehicle heading (unwrapped, so a hairpin is a smooth turn and never a jump)
    _headV = Float64List(n);
    var prev = 0.0;
    for (var i = 0; i < n; i++) {
      final s = travel(i / _hz).s;
      final d = 30 / (math.pow(2, _zoom[i]) * S);
      final a = at(math.max(0, s - d)).p, b = at(math.min(total, s + d)).p;
      var h = (b - a).distance > 1e-12 ? math.atan2(b.dy - a.dy, b.dx - a.dx) : prev;
      if (i > 0) {
        while (h - prev > math.pi) {
          h -= 2 * math.pi;
        }
        while (h - prev < -math.pi) {
          h += 2 * math.pi;
        }
      }
      _headV[i] = h;
      prev = h;
    }
    // camera bearing: a slow, subtle turn with the road (a part of the heavily smoothed heading)
    _bear = Float64List.fromList(_headV);
    _smooth(_bear, 1.3, _hz);
    final b0 = _tab(_bear, tIntro);
    final gain = o.vehicle == 'plane' ? .2 : .35;
    for (var i = 0; i < n; i++) {
      final r = gain * (_bear[i] - b0);
      _bear[i] = .6 * _tanh(r / .6); // at most ≈ 34°
    }
    _smooth(_headV, .12, _hz); // the vehicle turns fluidly through bends
  }

  static double _tanh(double x) {
    final e = math.exp(2 * x.clamp(-20.0, 20.0));
    return (e - 1) / (e + 1);
  }

  Offset _smoothCenter(double s, double z) {
    // average the path around the vehicle so the camera glides instead of shaking on every bend
    final span = W / S / math.pow(2, z) * .35;
    var acc = Offset.zero;
    const n = 9;
    for (var i = 0; i < n; i++) {
      acc += at(s + span * (i / (n - 1) - .5)).p;
    }
    return acc / n.toDouble();
  }

  _Cam _follow(double t) {
    final tr = travel(t);
    var z = _tab(_zoom, t);
    if (o.vehicle == 'plane' && tr.leg >= 0) z -= .7 * math.sin(math.pi * tr.lp);
    // a bit more tilt when close to the ground (ghat roads, hairpins)
    final pitch = pitchMax * (.65 + .35 * _clamp01((z - over.z - .4) / 2.5));
    return _Cam(_smoothCenter(tr.s, z), z, pitch, _tab(_bear, t));
  }

  /// Glide between two cameras. The centre moves with the change of view size, so a zoom-in / zoom-out
  /// looks like flying towards / away from the target instead of sliding sideways.
  _Cam _mix(_Cam a, _Cam b, double g) {
    final z = _lerp(a.z, b.z, g);
    final wa = math.pow(2, -a.z).toDouble(), wb = math.pow(2, -b.z).toDouble(), w = math.pow(2, -z).toDouble();
    final h = (wa - wb).abs() < 1e-12 ? g : _clamp01((wa - w) / (wa - wb));
    return _Cam(Offset.lerp(a.c, b.c, h)!, z, _lerp(a.pitch, b.pitch, g), _lerp(a.bearing, b.bearing, g));
  }

  _Cam cam(double t) {
    final ov = _Cam(over.c, over.z + .15 * _cubic(t / camIn0));
    if (t < camIn0) return ov;
    if (t < camIn1) return _mix(ov, _follow(t), _cubic((t - camIn0) / (camIn1 - camIn0)));
    if (t < tEnd) return _follow(t);
    return _mix(_follow(t), over, _cubic((t - tEnd) / camOut));
  }

  /// 3D view of a camera: tilt (pitch) and rotation (bearing) around the screen centre; when tilted the
  /// vehicle sits a little lower so more of the road ahead is visible.
  _View view(_Cam c) {
    final f = pitchMax > 0 ? _clamp01(c.pitch / pitchMax) : 0.0;
    final ys = H * .10 * f;
    final m = Matrix4.translationValues(W / 2, H / 2 + ys, 0)
      ..multiply(Matrix4.identity()..setEntry(3, 2, 1 / (1.3 * H)))
      ..multiply(Matrix4.rotationX(-c.pitch))
      ..multiply(Matrix4.rotationZ(-c.bearing))
      ..multiply(Matrix4.translationValues(-W / 2, -H / 2, 0));
    return _View(c, m.storage);
  }

  Offset toScreen(Offset w, _Cam c) {
    final k = math.pow(2, c.z) * S;
    return Offset((w.dx - c.c.dx) * k + W / 2, (w.dy - c.c.dy) * k + H / 2);
  }

  int _tz(double z) => z.round().clamp(1, 17);

  /// Tiles under the (tilted, rotated) screen: the ground area seen by the camera.
  Iterable<(int, int, int)> _visible(_View v) sync* {
    final c = v.c;
    final tz = _tz(c.z);
    final n = 1 << tz;
    final k = (math.pow(2, c.z) * S).toDouble(); // screen px per world unit
    const mg = 6.0;
    final q = <Offset>[];
    for (final s in [Offset(-mg, -mg), Offset(W + mg, -mg), Offset(W + mg, H + mg), Offset(-mg, H + mg)]) {
      final f = v.unproj(s) ?? s;
      q.add((c.c + (f - Offset(W / 2, H / 2)) / k) * (n / 256)); // in tiles
    }
    var x0 = q[0].dx, x1 = x0, y0 = q[0].dy, y1 = y0;
    for (final p in q) {
      x0 = math.min(x0, p.dx);
      x1 = math.max(x1, p.dx);
      y0 = math.min(y0, p.dy);
      y1 = math.max(y1, p.dy);
    }
    var area = 0.0;
    for (var i = 0; i < 4; i++) {
      final a = q[i], b = q[(i + 1) % 4];
      area += a.dx * b.dy - b.dx * a.dy;
    }
    final sg = area >= 0 ? 1.0 : -1.0;
    for (var y = math.max(0, y0.floor()); y <= math.min(n - 1, y1.floor()); y++) {
      for (var x = x0.floor(); x <= x1.floor(); x++) {
        // keep the tile when its centre is inside the footprint, or less than half a tile outside
        final p = Offset(x + .5, y + .5);
        var inside = true;
        for (var i = 0; i < 4 && inside; i++) {
          final a = q[i], b = q[(i + 1) % 4], e = b - a;
          final len = e.distance;
          if (len < 1e-9) continue;
          final cr = (e.dx * (p.dy - a.dy) - e.dy * (p.dx - a.dx)) * sg / len;
          if (cr < -.75) inside = false;
        }
        if (inside) yield (tz, x, y);
      }
    }
  }

  Set<String> neededTiles() {
    final need = <String>{};
    final n = (o.secs * fps).round();
    for (var i = 0; i < n; i += 2) {
      for (final (z, x, y) in _visible(view(cam(i / fps)))) {
        final m = 1 << z;
        need.add(_Tiles.key(z, ((x % m) + m) % m, y));
      }
    }
    return need;
  }

  // ---------------- drawing ----------------
  void _drawTiles(Canvas cv, _View v) {
    final c = v.c;
    final pnt = Paint()..filterQuality = FilterQuality.medium;
    for (final (z, x, y) in _visible(v)) {
      final m = 1 << z;
      final xx = ((x % m) + m) % m;
      // flat-screen rectangle of this tile (the canvas does the 3D tilt)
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
  Color get _backCol => o.map == 'map' ? const Color(0xFFE8710A) : const Color(0xFFFF8A3D);

  /// Where the road back home starts (world units along the path), or null.
  double? get _sBack => trip.hasReturn ? trip.stops[trip.stops.length - 2].s : null;

  Paint _st(double w, Color col, {double blur = 0}) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..color = col
    ..maskFilter = blur > 0 ? MaskFilter.blur(BlurStyle.normal, blur) : null;

  void _drawRoute(Canvas cv, _Cam c, double s) {
    cv.drawPath(_path(0, total, c), _st(7 * u, Colors.white.withValues(alpha: .45))); // the road still to come
    if (s <= 0) return;
    final sb = _sBack;
    final outEnd = sb == null ? s : math.min(s, sb);
    // on the way back, the outbound line fades a little so the return progress stands out
    final fade = sb == null || s <= sb ? 1.0 : 1 - .45 * _clamp01((s - sb) / math.max(1e-12, (total - sb) * .2));
    final done = _path(0, outEnd, c);
    cv.drawPath(done, _st(28 * u, _routeCol.withValues(alpha: .45 * fade), blur: 10 * u)); // glow
    cv.drawPath(done, _st(17 * u, Color.fromRGBO(0, 0, 0, .8 * fade))); // dark casing
    cv.drawPath(done, _st(10 * u, _routeCol.withValues(alpha: fade)));
    if (sb != null && s > sb) {
      // the road home: warm orange, drawn on top
      final back = _path(sb, s, c);
      cv.drawPath(back, _st(26 * u, _backCol.withValues(alpha: .45), blur: 10 * u));
      cv.drawPath(back, _st(15 * u, const Color(0xCC000000)));
      cv.drawPath(back, _st(9 * u, _backCol));
    }
  }

  void _text(Canvas cv, String s, Offset center, double size,
      {FontWeight w = FontWeight.w700, Color color = Colors.white, double? maxW, double alpha = 1, bool shadow = true}) {
    if (alpha <= 0 || s.trim().isEmpty) return;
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

  /// Rounded label with an optional coloured badge on the left. Nothing is drawn for an empty label.
  void _pill(Canvas cv, String s, Offset center, double size, {double alpha = 1, Color? badge, String badgeTxt = ''}) {
    if (alpha <= 0 || s.trim().isEmpty) return;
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

  Color _stopCol(VStop st) => st.home
      ? _backCol
      : (st.kind == 0 ? const Color(0xFF1F8A55) : (st.kind == 2 ? const Color(0xFFE2493E) : const Color(0xFF1A73E8)));
  String _stopTxt(VStop st) => st.kind == 0 ? 'S' : (st.home ? 'H' : '${st.idx}');

  void _drawStops(Canvas cv, _View v, double t) {
    final c = v.c;
    for (final st in trip.stops) {
      final p = v.proj(toScreen(_w(st.p), c));
      if (p.dx < -100 || p.dy < -100 || p.dx > W + 100 || p.dy > H + 100) continue;
      final rt = reachT[st.idx];
      if (t < rt) {
        cv.drawCircle(p, 8 * u, Paint()..color = Colors.white.withValues(alpha: .85));
        cv.drawCircle(p, 4.5 * u, Paint()..color = _stopCol(st).withValues(alpha: .85));
        continue;
      }
      final e = t - rt;
      final col = _stopCol(st);
      // a ring ripples out as the pin drops
      if (e < .6) {
        final q = e / .6;
        cv.drawCircle(
            p,
            24 * u * (1 + 1.3 * _outCubic(q)),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 5 * u * (1 - q)
              ..color = col.withValues(alpha: .75 * (1 - q)));
      }
      final k = _bounce(e);
      final a = _clamp01(e / .08);
      final r = 24 * u * k;
      cv.drawCircle(p + Offset(0, 3 * u), r + 6 * u,
          Paint()
            ..color = Colors.black.withValues(alpha: .35 * a)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, 6 * u));
      cv.drawCircle(p, r + 5 * u, Paint()..color = Colors.white.withValues(alpha: a));
      cv.drawCircle(p, r, Paint()..color = col.withValues(alpha: a));
      _text(cv, _stopTxt(st), p, 22 * u * k, alpha: a, shadow: false);
    }
  }

  void _drawVehicle(Canvas cv, _View v, double t) {
    final c = v.c;
    final tr = travel(t);
    final w0 = at(tr.s).p;
    final p = v.proj(toScreen(w0, c));
    // smoothed heading (no snapping on hairpins), turned into a screen angle through the 3D view
    final h = _tab(_headV, t);
    final eps = 12 / (math.pow(2, c.z) * S);
    final q = v.proj(toScreen(w0 + Offset(math.cos(h), math.sin(h)) * eps, c));
    final ang = (q - p).distance > 1e-6 ? math.atan2(q.dy - p.dy, q.dx - p.dx) + math.pi / 2 : 0.0;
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

  void _shade(Canvas cv, double pitch) {
    if (pitch > .01) {
      // soft haze towards the far edge when the map is tilted (gives depth)
      final hz = Rect.fromLTWH(0, 0, W.toDouble(), H * .30);
      final a = .45 * _clamp01(pitch / math.max(.01, pitchMax));
      cv.drawRect(
          hz,
          Paint()
            ..shader = ui.Gradient.linear(hz.topCenter, hz.bottomCenter,
                [Color.fromRGBO(196, 214, 230, a), const Color(0x00C4D6E6)]));
    }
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

  /// Until when the name of stop [i] stays on screen: until the next place replaces it, at most 2.2 s, and
  /// shortly after the vehicle leaves when the next road is long (it never sticks during a long drive).
  double _labelEnd(int i) {
    var end = reachT[i] + 2.2;
    if (i < legT.length) {
      final l = legT[i];
      if (l.$2 - l.$1 > 1.2) end = math.min(end, l.$1 + .5);
    }
    return end;
  }

  void paint(Canvas cv, double t) {
    final c = cam(t);
    final v = view(c);
    cv.drawRect(Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble()), Paint()..color = const Color(0xFF1B2A22));
    final tr = travel(t);
    // the ground (map + route) is drawn flat and tilted by the canvas
    cv.save();
    cv.transform(v.m);
    _drawTiles(cv, v);
    _drawRoute(cv, c, tr.s);
    cv.restore();
    // pins and the vehicle stand upright on the tilted map
    _drawStops(cv, v, t);
    if (t >= tIntro - .3) _drawVehicle(cv, v, t);
    _shade(cv, c.pitch);

    final topY = H * (W > H ? .11 : .09);
    // ONE title layer: big in the middle for the intro, glides up to the top, grows a little for the outro.
    // (Never two copies on screen, so no ghosting while it moves.)
    final tA = tIntro - .25, tB = tIntro + .55;
    final double ty, ts;
    if (t < tA) {
      ty = H * .40;
      ts = 66 * u;
    } else if (t < tB) {
      final g = _cubic((t - tA) / (tB - tA));
      ty = _lerp(H * .40, topY, g);
      ts = _lerp(66, 40, g) * u;
    } else {
      final g = _cubic((t - tEnd - .5) / .6);
      ty = topY + 6 * u * g;
      ts = _lerp(40, 52, g) * u;
    }
    final fadeIn = _clamp01(t / .5);
    _text(cv, trip.title, Offset(W / 2, ty), ts, alpha: fadeIn);
    _text(cv, trip.sub, Offset(W / 2, H * .40 + 80 * u), 34 * u, w: FontWeight.w500, alpha: fadeIn * _clamp01((tA - t) / .3));

    // while travelling: distance counter + the place just reached
    final ta = t > tB - .2 ? _clamp01((t - tB + .2) / .4) * _clamp01((tEnd + .4 - t) / .4) : 0.0;
    if (ta > 0) {
      _pill(cv, _km(kmAt(tr.s)), Offset(W / 2, topY + 62 * u), 26 * u, alpha: ta);
      final py = H * (W > H ? .86 : .84);
      final last = trip.stops.length - 1;
      for (var i = last; i >= 0; i--) {
        final rt = reachT[i];
        if (t < rt) continue;
        final end = _labelEnd(i);
        if (t < end) {
          final la = _clamp01((t - rt) / .3) * _clamp01((end - t) / .35);
          final st = trip.stops[i];
          _pill(cv, st.name, Offset(W / 2, py), 30 * u, alpha: la * ta, badge: _stopCol(st), badgeTxt: _stopTxt(st));
        }
        break;
      }
      // on the road back home: "Heading home" instead of the last place's name
      if (trip.hasReturn) {
        final h0 = _labelEnd(last - 1), h1 = reachT[last];
        if (t >= h0 && t < h1) {
          final ha = _clamp01((t - h0) / .3) * _clamp01((h1 - t) / .3);
          _pill(cv, '🏠 Heading home', Offset(W / 2, py), 30 * u, alpha: ha * ta);
        }
      }
    }
    // outro: summary
    final oa = _clamp01((t - tEnd - .9) / .6);
    if (oa > 0) {
      final places = trip.places;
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
      Uint8List? pcm;
      if (o.sound) {
        onProgress('Adding music…', .3);
        await Future<void>.delayed(Duration.zero);
        pcm = TripAudio(this).render(n);
      }
      await sink.start(W, H, fps, o.bitrate(), audioRate: pcm != null ? TripAudio.rate : 0);
      final bpf = TripAudio.rate ~/ fps * 2; // audio bytes per video frame (16-bit mono)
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
        await sink.add(bd!.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes),
            pcm != null && sink.audioOn ? Uint8List.sublistView(pcm, i * bpf, (i + 1) * bpf) : null);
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
    final v = view(cam(t));
    final need = <String>{};
    for (final (z, x, y) in _visible(v)) {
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

/// The video's sound, made in code (no audio files, nothing to license): light ambient music, a soft whoosh on
/// the camera's fly-in and fly-out, a "pop" (rising notes) as each place drops in, and a chime for the summary.
class TripAudio {
  static const rate = 48000; // 1600 samples per video frame at 30 fps
  final TripVideo v;
  TripAudio(this.v);

  /// 16-bit little-endian mono PCM for [frames] video frames.
  Uint8List render(int frames) {
    final n = rate ~/ TripVideo.fps * frames;
    final b = Float64List(n);
    _music(b);
    _whoosh(b, TripVideo.camIn0 - .15, v.camIn1 - TripVideo.camIn0 + .3, 11);
    _whoosh(b, v.tEnd - .1, TripVideo.camOut + .3, 23);
    for (var i = 1; i < v.reachT.length; i++) {
      _pop(b, v.reachT[i], i);
    }
    _chime(b, v.tEnd + .9);
    final out = ByteData(n * 2);
    for (var i = 0; i < n; i++) {
      final x = TripVideo._tanh(b[i] * 1.1) * .92; // soft limiter: never clips
      out.setInt16(i * 2, (x * 32767).round(), Endian.little);
    }
    return out.buffer.asUint8List();
  }

  void _music(Float64List b) {
    final n = b.length, dur = n / rate;
    const chords = [
      [130.81, 164.81, 196.00, 246.94], // Cmaj7
      [110.00, 130.81, 164.81, 196.00], // Am7
      [87.31, 130.81, 174.61, 220.00], // Fmaj7
      [98.00, 146.83, 196.00, 246.94], // G6
    ];
    const bar = 2.4, tw = 2 * math.pi;
    // warm pad, chords cross-fading into each other
    for (var ci = 0; ci * bar < dur; ci++) {
      final ch = chords[ci % 4];
      final t0 = ci * bar - .5, t1 = (ci + 1) * bar + .7;
      final i0 = math.max(0, (t0 * rate).floor()), i1 = math.min(n, (t1 * rate).ceil());
      for (final f in ch) {
        for (var i = i0; i < i1; i++) {
          final t = i / rate;
          final env = math.min(1.0, (t - t0) / .9) * math.min(1.0, (t1 - t) / .9);
          final s = math.sin(tw * f * t) + .5 * math.sin(tw * f * 1.004 * t) + .22 * math.sin(tw * 2 * f * t);
          b[i] += .02 * env * s;
        }
      }
    }
    // soft bell arpeggio over it
    const step = .3, pat = [0, 2, 1, 3, 2, 1, 3, 2];
    for (var j = 0; j * step < dur - .4; j++) {
      final t0 = j * step;
      final f = chords[(t0 / bar).floor() % 4][pat[j % 8]] * 4;
      final g = j % 4 == 0 ? .045 : .03;
      final i0 = (t0 * rate).floor(), i1 = math.min(n, ((t0 + 1.0) * rate).ceil());
      for (var i = i0; i < i1; i++) {
        final l = i / rate - t0;
        final env = math.min(1.0, l / .004) * math.exp(-l / .28);
        b[i] += g * env * (math.sin(tw * f * l) + .3 * math.sin(tw * 2.01 * f * l) * math.exp(-l / .12));
      }
    }
    // music fades in and out
    for (var i = 0; i < n; i++) {
      final t = i / rate;
      b[i] *= math.min(1.0, t / .8) * _clamp01((dur - t) / 1.5);
    }
  }

  void _whoosh(Float64List b, double t0, double len, int seed) {
    final r = math.Random(seed);
    final i0 = math.max(0, (t0 * rate).floor()), i1 = math.min(b.length, ((t0 + len) * rate).ceil());
    var lp1 = 0.0, lp2 = 0.0;
    for (var i = i0; i < i1; i++) {
      final q = _clamp01((i / rate - t0) / len);
      final sw = math.sin(math.pi * q);
      final a = .015 + .2 * sw; // the "air" gets brighter in the middle of the move
      lp1 += a * (r.nextDouble() * 2 - 1 - lp1);
      lp2 += a * .3 * (lp1 - lp2);
      b[i] += 1.1 * sw * sw * (lp1 - lp2);
    }
  }

  void _pop(Float64List b, double t0, int k) {
    const pent = [0, 2, 4, 7, 9, 12, 14, 16, 19, 21, 24];
    final base = 620 * math.pow(2, pent[(k - 1) % pent.length] / 12).toDouble();
    final i0 = math.max(0, (t0 * rate).floor()), i1 = math.min(b.length, ((t0 + .18) * rate).ceil());
    var ph = 0.0;
    for (var i = i0; i < i1; i++) {
      final l = i / rate - t0;
      final f = base * (1 + .7 * math.exp(-l / .02)); // quick downward "bloop"
      ph += 2 * math.pi * f / rate;
      b[i] += .3 * math.min(1.0, l / .002) * math.exp(-l / .05) * math.sin(ph);
    }
  }

  void _chime(Float64List b, double t0) {
    final i0 = math.max(0, (t0 * rate).floor()), i1 = math.min(b.length, ((t0 + 1.6) * rate).ceil());
    for (var i = i0; i < i1; i++) {
      final l = i / rate - t0;
      final e = math.min(1.0, l / .005) * math.exp(-l / .5);
      b[i] += .09 * e * (math.sin(2 * math.pi * 1046.5 * l) + .7 * math.sin(2 * math.pi * 1568.0 * l));
    }
  }
}
