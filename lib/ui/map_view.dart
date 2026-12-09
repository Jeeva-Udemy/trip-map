import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../core/config.dart';
import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import '../services/friends.dart';
import '../services/map_extras.dart';
import '../services/map_style.dart';
import '../services/net.dart';
import '../state/app_state.dart';
import 'common.dart';

const _rt = '#1a73e8', _vc = '#8a939c';

/// The map: raster tiles (Esri / TomTom) + everything the app draws (routes, numbered places, you).
class TgMap extends StatefulWidget {
  final double bottomPad;
  const TgMap({super.key, this.bottomPad = 200});
  @override
  State<TgMap> createState() => TgMapState();
}

class TgMapState extends State<TgMap> {
  MapLibreMapController? c;
  bool ready = false;
  String styleKey = '';
  String style = '';
  Timer? _deb;
  Offset? _down;
  double _moved = 0;

  // TomTom going up / down only matters when the picture uses it (TomTom tiles or the traffic layer):
  // otherwise a TomTom hiccup re-drew the whole map for nothing.
  String _key() =>
      '${MapStyle.lyr()}|${Net.prov()}|${MapStyle.traffic() && Net.ttOn()}|${MapStyle.key(TG.light)}|${Net.ttTiles()}';

  /// Where the camera was: a re-created map (new style, internet lost / back) opens here
  /// instead of zoomed out over the whole country.
  static CameraPosition? _lastCam;

  void _saveCam() {
    final cp = c?.cameraPosition;
    if (cp != null && cp.zoom > 1) {
      _lastCam = cp;
      app.camZoom = cp.zoom;
    }
  }

  @override
  void initState() {
    super.initState();
    styleKey = _key();
    style = _created = MapStyle.build(light: TG.light);
    app.addListener(_changed);
    Friends.i.addListener(_changed);
    MapExtras.i.addListener(_changed);
    app.camReq.addListener(_cam);
    Net.ttChanged.addListener(_restyle);
    Net.onlineChanges.addListener(_restyle);
  }

  @override
  void dispose() {
    app.removeListener(_changed);
    Friends.i.removeListener(_changed);
    MapExtras.i.removeListener(_changed);
    app.camReq.removeListener(_cam);
    Net.ttChanged.removeListener(_restyle);
    Net.onlineChanges.removeListener(_restyle);
    _deb?.cancel();
    super.dispose();
  }

  /// Map type / provider / traffic / theme changed → new style.
  void _restyle() {
    final k = _key();
    if (k == styleKey) return;
    styleKey = k;
    _saveCam();
    ready = false;
    _sent.clear();
    final ns = MapStyle.build(light: TG.light);
    final m = c;
    if (m == null) {
      setState(() => style = _created = ns);
      return;
    }
    // Change the picture inside the same native map. Throwing the map away and making a new one
    // (a new key) left a black screen on some Android phones until the app was reopened.
    style = ns;
    final seq = ++_styleSeq;
    () async {
      try {
        await m.setStyle(ns);
      } catch (_) {
        if (mounted && seq == _styleSeq) {
          setState(() {
            _mapGen++; // last resort: a new map
            _created = ns;
          });
        }
        return;
      }
      // onStyleLoadedCallback adds our layers again; if a phone doesn't call it, do it ourselves
      await Future.delayed(const Duration(milliseconds: 2500));
      if (mounted && seq == _styleSeq && !ready) _onStyle();
    }();
  }

  int _styleSeq = 0, _mapGen = 0;

  /// The style the native map was created with. Later changes go through setStyle (above), so the widget
  /// keeps this one and doesn't ask the map to load a style twice.
  String _created = '';

  void restyle() => _restyle();

  void _changed() {
    if (_key() != styleKey) {
      _restyle();
      return;
    }
    _deb?.cancel();
    _deb = Timer(const Duration(milliseconds: 30), _sync);
  }

  Future<void> _onStyle() async {
    final m = c;
    if (m == null) return;
    _sent.clear();
    _navInset = false; // a new map starts without the navigation offset
    final empty = {'type': 'FeatureCollection', 'features': <dynamic>[]};
    try {
      await m.addGeoJsonSource('lines', empty);
      await m.addGeoJsonSource('pts', empty);
      await m.addGeoJsonSource('bub', empty);
      await m.addGeoJsonSource('cone', empty);
      await m.addGeoJsonSource('me', empty);
      await m.addFillLayer('cone', 'cone', const FillLayerProperties(fillColor: _rt, fillOpacity: .35));
      await m.addLineLayer(
          'lines',
          'l-casing',
          LineLayerProperties(
              lineColor: '#ffffff',
              lineWidth: ['+', ['get', 'w'], 4],
              lineOpacity: ['*', ['get', 'op'], .9],
              lineJoin: 'round',
              lineCap: 'round',
              lineSortKey: ['get', 'z']),
          filter: ['==', ['get', 'cas'], 1]);
      await m.addLineLayer(
          'lines',
          'l-solid',
          LineLayerProperties(
              lineColor: ['get', 'c'],
              lineWidth: ['get', 'w'],
              lineOpacity: ['get', 'op'],
              lineJoin: 'round',
              lineCap: 'round',
              lineSortKey: ['get', 'z']),
          filter: ['==', ['get', 'dash'], 0]);
      await m.addLineLayer(
          'lines',
          'l-dash',
          LineLayerProperties(
              lineColor: ['get', 'c'],
              lineWidth: ['get', 'w'],
              lineOpacity: ['get', 'op'],
              lineDasharray: [2, 1.8],
              lineSortKey: ['get', 'z']),
          filter: ['==', ['get', 'dash'], 1]);
      await m.addCircleLayer(
          'pts',
          'c-main',
          CircleLayerProperties(
              circleRadius: ['get', 'r'],
              circleColor: ['get', 'c'],
              circleOpacity: ['get', 'op'],
              circleStrokeColor: ['get', 'sc'],
              circleStrokeWidth: ['get', 'sw'],
              circleStrokeOpacity: ['get', 'sop'],
              circleSortKey: ['get', 'z']));
      await m.addSymbolLayer(
          'pts',
          's-num',
          SymbolLayerProperties(
              textField: ['get', 'num'],
              textFont: Cfg.fontBold,
              textSize: 11.5,
              textColor: ['get', 'tc'],
              textOpacity: ['get', 'op'],
              textAllowOverlap: true,
              textIgnorePlacement: true),
          filter: ['has', 'num']);
      await m.addSymbolLayer(
          'pts',
          's-lbl',
          SymbolLayerProperties(
              textField: ['get', 'lbl'],
              textFont: Cfg.fontRegular,
              textSize: 11.5,
              textColor: MapStyle.darkBase(TG.light) ? '#f4f1ea' : '#18221c',
              textHaloColor: MapStyle.darkBase(TG.light) ? '#08100c' : '#f4f0e6',
              textHaloWidth: 2,
              textOpacity: ['get', 'lop'],
              textVariableAnchor: ['left', 'right', 'top', 'bottom'],
              textRadialOffset: 1.3,
              textJustify: 'auto',
              textMaxWidth: 14),
          filter: ['has', 'lbl']);
      await m.addSymbolLayer(
          'bub',
          's-bub',
          SymbolLayerProperties(
              textField: ['get', 't'],
              textFont: Cfg.fontBold,
              textSize: 12.5,
              textColor: ['get', 'tc'],
              textHaloColor: ['get', 'hc'],
              textHaloWidth: 3,
              textAllowOverlap: true,
              textOffset: [0, -1.4]));
      // you: a blue arrow that points the way you are moving (added last = drawn on top);
      // while navigating, the vehicle you travel by (car, bike, bus, train, flight) like Google Maps
      try {
        await m.addImage('nav-arrow', await _arrowPng());
      } catch (_) {}
      for (final k in ['nav-car', 'nav-bike', 'nav-bus', 'nav-train', 'nav-flight']) {
        try {
          await m.addImage(k, await _vehPng(k));
        } catch (_) {}
      }
      await m.addSymbolLayer(
          'me',
          's-me',
          SymbolLayerProperties(
              iconImage: ['get', 'ic'],
              // the walking arrow stays small; car, bike, bus, train and flight are drawn bigger (were too small)
              // and grow a little more as you zoom in, like Google Maps
              iconSize: [
                'interpolate', ['linear'], ['zoom'],
                10, ['match', ['get', 'ic'], 'nav-arrow', .45, .8],
                16, ['match', ['get', 'ic'], 'nav-arrow', .5, 1.0],
                19, ['match', ['get', 'ic'], 'nav-arrow', .55, 1.2],
              ],
              iconRotate: ['get', 'h'],
              iconRotationAlignment: 'map',
              iconPitchAlignment: 'map',
              iconAllowOverlap: true,
              iconIgnorePlacement: true));
      ready = true;
      _sync();
      // the map was re-created while following you: zoom back in on you
      if (app.trk.on && app.trk.follow) Future.microtask(app.recentre);
    } catch (_) {}
  }

  double _lastH = 0;
  bool _navInset = false;

  /// While navigating, you sit low on the screen (more road ahead visible), like Google Maps.
  void _insets(bool nav) {
    if (nav == _navInset || c == null) return;
    _navInset = nav;
    final h = MediaQuery.sizeOf(context).height;
    try {
      c!.updateContentInsets(EdgeInsets.only(top: nav ? h * .38 : 0, bottom: nav ? 90 : 0), true);
    } catch (_) {}
  }

  /// Vehicles seen from above, front pointing up (north) — the map turns them to your direction.
  static Future<Uint8List> _vehPng(String k) async {
    const s = 128.0;
    final rec = ui.PictureRecorder();
    final cv = Canvas(rec);
    const c = Offset(s / 2, s / 2);
    const blue = Color(0xFF1A73E8), dark = Color(0xFF0B3D91);
    final shadow = Paint()
      ..color = const Color(0x66000000)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
    final white = Paint()..color = Colors.white;
    if (k == 'nav-car') {
      final body = RRect.fromRectAndRadius(Rect.fromCenter(center: c, width: s * .40, height: s * .74), const Radius.circular(18));
      cv.drawRRect(body.shift(const Offset(0, 4)), shadow);
      cv.drawRRect(body.inflate(4), white);
      cv.drawRRect(body, Paint()..color = blue);
      // windscreen (front) and rear window
      final ws = Path()
        ..moveTo(s * .34, s * .36)
        ..lineTo(s * .66, s * .36)
        ..lineTo(s * .62, s * .46)
        ..lineTo(s * .38, s * .46)
        ..close();
      cv.drawPath(ws, Paint()..color = dark);
      cv.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTRB(s * .38, s * .68, s * .62, s * .76), const Radius.circular(4)), Paint()..color = dark);
      // roof
      cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(s * .37, s * .48, s * .63, s * .66), const Radius.circular(6)),
          Paint()..color = const Color(0xFF4A90F0));
      // headlights
      cv.drawCircle(Offset(s * .38, s * .18), 4, Paint()..color = const Color(0xFFFFF59D));
      cv.drawCircle(Offset(s * .62, s * .18), 4, Paint()..color = const Color(0xFFFFF59D));
    } else if (k == 'nav-bike') {
      final body = RRect.fromRectAndRadius(Rect.fromCenter(center: c, width: s * .20, height: s * .70), const Radius.circular(12));
      cv.drawRRect(body.shift(const Offset(0, 4)), shadow);
      cv.drawRRect(body.inflate(4), white);
      cv.drawRRect(body, Paint()..color = blue);
      // handlebar and rider's helmet
      cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(s * .26, s * .27, s * .74, s * .33), const Radius.circular(4)), white);
      cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(s * .28, s * .28, s * .72, s * .32), const Radius.circular(3)),
          Paint()..color = dark);
      cv.drawCircle(Offset(s / 2, s * .48), s * .11, white);
      cv.drawCircle(Offset(s / 2, s * .48), s * .09, Paint()..color = dark);
    } else {
      // bus / train / flight: a blue disc with the symbol, and a pointer showing the direction
      final ic = k == 'nav-bus' ? Icons.directions_bus : (k == 'nav-train' ? Icons.train : Icons.flight);
      cv.drawCircle(c + const Offset(0, 4), s * .36, shadow);
      final ptr = Path()
        ..moveTo(s / 2, s * .04)
        ..lineTo(s * .62, s * .20)
        ..lineTo(s * .38, s * .20)
        ..close();
      cv.drawPath(ptr, Paint()..color = blue);
      cv.drawCircle(c, s * .36, white);
      cv.drawCircle(c, s * .31, Paint()..color = blue);
      final tp = TextPainter(
          text: TextSpan(
              text: String.fromCharCode(ic.codePoint),
              style: TextStyle(fontSize: s * .38, fontFamily: ic.fontFamily, package: ic.fontPackage, color: Colors.white)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(cv, c - Offset(tp.width / 2, tp.height / 2));
    }
    final img = await rec.endRecording().toImage(s.toInt(), s.toInt());
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return bd!.buffer.asUint8List();
  }

  /// The "you are here" arrow (Google-Maps style): white ring, blue disc, white arrow pointing up (north).
  /// The map turns it to your direction of travel.
  static Future<Uint8List> _arrowPng() async {
    const s = 112.0;
    final rec = ui.PictureRecorder();
    final cv = Canvas(rec);
    const c = Offset(s / 2, s / 2);
    cv.drawCircle(c + const Offset(0, 3), s * .40, Paint()
      ..color = const Color(0x55000000)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
    cv.drawCircle(c, s * .40, Paint()..color = Colors.white);
    cv.drawCircle(c, s * .33, Paint()..color = const Color(0xFF1A73E8));
    final arrow = Path()
      ..moveTo(s / 2, s * .20)
      ..lineTo(s * .70, s * .72)
      ..lineTo(s / 2, s * .60)
      ..lineTo(s * .30, s * .72)
      ..close();
    cv.drawPath(arrow, Paint()..color = Colors.white);
    final img = await rec.endRecording().toImage(s.toInt(), s.toInt());
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return bd!.buffer.asUint8List();
  }

  // ---------------- what to draw (port of the web app's draw()) ----------------
  Map<String, dynamic> _line(List<LL> pts, String c, double w, double op,
          {bool dash = false, bool cas = false, int z = 0, String kind = '', int k = -1}) =>
      {
        'type': 'Feature',
        'geometry': {
          'type': 'LineString',
          'coordinates': pts.map((p) => [p.o, p.a]).toList()
        },
        'properties': {'c': c, 'w': w, 'op': op, 'dash': dash ? 1 : 0, 'cas': cas ? 1 : 0, 'z': z, 'kind': kind, 'k': k}
      };

  Map<String, dynamic> _pt(LL p, Map<String, dynamic> props) => {
        'type': 'Feature',
        'geometry': {
          'type': 'Point',
          'coordinates': [p.o, p.a]
        },
        'properties': {'op': 1, 'sop': 1, 'sw': 0, 'sc': '#ffffff', 'tc': '#ffffff', 'lop': 1, 'z': 0, ...props}
      };

  Future<void> _sync() async {
    final m = c;
    if (m == null || !ready || !mounted) return;
    final a = app;
    final lines = <Map<String, dynamic>>[], pts = <Map<String, dynamic>>[], bub = <Map<String, dynamic>>[];
    final cone = <Map<String, dynamic>>[], me = <Map<String, dynamic>>[];
    final zoom = m.cameraPosition?.zoom ?? 5;
    final nd = a.nDays();
    bool offDay(int i) => a.dayF >= 0 && i < a.order.length && a.order[i].day != a.dayF;
    // live navigation: only the road being followed (no other routes), the part behind you in grey
    final nav = a.navOn && a.trk.on;
    _insets(nav);
    final navLeg = nav ? a.trk.navLeg : null;
    final trip = a.tripMode;
    if (a.start != null) {
      final dim = a.legs.isNotEmpty;
      final r = a.route;
      if (r != null && r.pts.length > 1 && (!nav || navLeg == null || identical(navLeg, r))) {
        final al = r.alts.length > 1 && !nav ? r.alts : null;
        if (al != null) {
          for (var k = 0; k < al.length; k++) {
            if (k == r.sel) continue;
            lines.add(_line(al[k].pts, '#8ab4f8', 5, dim ? .25 : .95, cas: !dim, z: 1, kind: 'alt', k: k));
          }
        }
        lines.add(_line(r.pts, _rt, al != null ? 5 : 4, dim ? .3 : (al != null ? .95 : .6), cas: al != null && !dim, z: 2));
        if (!dim) {
          for (final t in r.traffic) {
            final i1 = math.min(t.i1 + 1, r.pts.length);
            if (t.i0 < 0 || t.i0 >= i1) continue;
            final seg = r.pts.sublist(t.i0, i1);
            if (seg.length > 1) {
              lines.add(_line(seg, t.m >= 3 ? '#d93025' : (t.m == 2 ? '#e8710a' : '#f9ab00'), 5, 1, z: 3));
            }
          }
        }
        if (!nav) pts.add(_pt(r.pts.first, {'r': 11, 'c': _rt, 'sw': 2, 'num': 'A', 'z': 5}));
        if (!trip) {
          // Trip Mode off: the destination itself, like Google Maps
          final dn = a.dest?.name ?? '';
          pts.add(_pt(r.pts.last, {'r': 10, 'c': '#d93025', 'sw': 3, 'z': 6, if (dn.isNotEmpty) 'lbl': dn}));
        }
        final stops = a.dest?.stops ?? [];
        for (var i = 0; i < stops.length; i++) {
          pts.add(_pt(stops[i].ll, {'r': 11, 'c': '#ffffff', 'sc': _rt, 'sw': 3, 'num': String.fromCharCode(66 + i), 'tc': _rt, 'z': 5}));
        }
        // time bubbles: tap one to choose that route
        if (al != null && a.legs.isEmpty) {
          for (var k = 0; k < al.length; k++) {
            final p = _bubbleAt(al, k);
            if (p == null) continue;
            final sel = k == r.sel;
            // ⭐ = the best road to travel (main roads), not just the fastest
            final star = k == 0 && al.every((x) => x.major >= 0) ? '⭐ ' : '';
            bub.add(_pt(p, {'t': '$star${fmt(al[k].min)}', 'tc': sel ? '#ffffff' : '#1967d2', 'hc': sel ? _rt : '#ffffff', 'k': k, 'kind': 'bub'}));
          }
        }
      }
      // Trip Mode off and no road (yet): still show where you are going, and where from
      final d0 = a.dest;
      if (!trip && d0 != null && (r == null || r.pts.length < 2)) {
        final f = d0.from;
        if (f != null && f.name != 'My location') {
          pts.add(_pt(LL(f.lat, f.lng), {'r': 11, 'c': _rt, 'sw': 2, 'num': 'A', 'z': 5}));
        }
        pts.add(_pt(LL(d0.lat, d0.lng), {'r': 10, 'c': '#d93025', 'sw': 3, 'z': 6, if (d0.name.isNotEmpty) 'lbl': d0.name}));
      }
      final t = trip ? a.tour : null;
      if (t != null) {
        for (final pass in [true, false]) {
          for (var i = 0; i < t.legs.length; i++) {
            final l = t.legs[i];
            final v = i < a.order.length && a.isV(a.order[i].p);
            if (v != pass) continue;
            final col = v ? _vc : (nd > 1 && i < a.order.length ? dayCol(a.order[i].day) : _rt);
            final f = offDay(i) ? .22 : 1.0;
            if (l.straight) {
              lines.add(_line(l.pts, col, 3, (dim ? .3 : .8) * f, dash: true, z: 4));
            } else {
              lines.add(_line(l.pts, col, 5, (dim ? .35 : (v ? .9 : 1)) * f, cas: !dim && f == 1, z: v ? 4 : 5));
            }
          }
        }
      } else if (a.order.isNotEmpty) {
        lines.add(_line([a.tour0.ll, ...a.order.map((o) => o.p.ll)], '#${TG.mk.toARGB32().toRadixString(16).substring(2)}', 2.5, .6,
            dash: true, z: 4));
      }
      for (final g in a.legs) {
        lines.add(_line(g.pts, g.c, g.dash ? 3.5 : 6, 1, dash: g.dash, cas: !g.dash, z: 6));
      }
      if (a.trk.on && a.trk.rr != null) {
        lines.add(_line(a.trk.rr!.p.pts, _rt, nav ? 7 : 5, 1, cas: true, z: 7));
      }
      // the road already driven: grey, drawn over the blue (like Google Maps)
      if (navLeg != null) {
        final done = _travelled(navLeg, a.trk.navS);
        if (done.length > 1) lines.add(_line(done, MapStyle.darkBase(TG.light) ? '#5f6b7a' : '#9aa0a6', nav ? 7 : 5, .95, z: 8));
      }
      if (trip) pts.add(_pt(a.start!.ll, {'r': 8, 'c': '#ffffff', 'sc': _rt, 'sw': 4, 'z': 6}));
      final mk = '#${TG.mk.toARGB32().toRadixString(16).substring(2)}';
      for (var i = 0; i < a.order.length; i++) {
        final o = a.order[i];
        final v = a.isV(o.p), off = offDay(i);
        final n = o.p.n.length > 32 ? '${o.p.n.substring(0, 31)}…' : o.p.n;
        pts.add(_pt(o.p.ll, {
          'r': i == a.selected ? 15 : 11,
          'c': v ? _vc : (nd > 1 ? dayCol(o.day) : mk),
          'sw': 2,
          'op': off ? .3 : 1,
          'sop': off ? .3 : 1,
          'num': '${i + 1}',
          if (!off) 'lbl': n,
          'lop': v ? .7 : 1,
          'z': i == a.selected ? 20 : 10,
          'kind': 'place',
          'i': i,
        }));
      }
    }
    // friends sharing their location (👥)
    final fr = Friends.i;
    if (fr.show || fr.watching || fr.routeTo != null) {
      final rt = fr.route;
      if (rt != null && rt.pts.length > 1) lines.add(_line(rt.pts, '#8e24aa', 5, .95, cas: true, z: 9));
      for (final m in fr.members) {
        if (m.me || !m.hasPos) continue;
        final on = m.active;
        pts.add(_pt(m.ll, {
          'r': 13,
          'c': on ? '#8e24aa' : '#9e9e9e',
          'sw': 3,
          'num': m.short.isNotEmpty ? m.short[0].toUpperCase() : '?',
          'lbl': on ? m.short : '${m.short} (last seen)',
          'op': on ? 1 : .6,
          'z': 35,
        }));
      }
    }
    // extra markers: hazards, petrol pumps, hotels / food, the meet-up point, diary photos
    for (final x in MapExtras.i.all) {
      pts.add(_pt(x.p, {
        'r': 10,
        'c': x.color,
        'sw': 2,
        'num': x.letter,
        if (x.label.isNotEmpty && zoom >= 11) 'lbl': x.label.length > 28 ? '${x.label.substring(0, 27)}…' : x.label,
        'z': 25,
        if (x.kind.isNotEmpty) 'kind': x.kind,
      }));
    }
    final pin = a.pinPt;
    if (pin != null) {
      if (pin.acc > 0) {
        pts.add(_pt(LL(pin.a, pin.o),
            {'r': math.max(6, pin.acc / metersPerPixel(pin.a, zoom)), 'c': '#e53935', 'op': .12, 'sop': 0, 'z': 30}));
      }
      pts.add(_pt(LL(pin.a, pin.o), {'r': 9, 'c': '#e53935', 'sw': 3, 'z': 31, if (pin.n.isNotEmpty) 'lbl': pin.n}));
    }
    if (a.focusPt != null) {
      pts.add(_pt(a.focusPt!, {'r': 22, 'c': '#f4b400', 'op': 0, 'sc': '#f4b400', 'sw': 4, 'z': 32}));
    }
    ({double a, double o, double acc, double? h})? g;
    if (a.trk.on && a.trk.disp != null) {
      g = a.trk.disp;
    } else if (a.gpsPos != null && (a.start == null || !trip || a.dest?.from?.name == 'My location')) {
      // your position (the blue dot), like Google Maps — also with a route on the map
      g = (a: a.gpsPos!.lat, o: a.gpsPos!.lng, acc: 0.0, h: null);
    }
    final gg = g;
    if (gg != null) {
      final g = gg;
      final mpp = metersPerPixel(g.a, zoom);
      if (g.acc > 0 && !nav) {
        pts.add(_pt(LL(g.a, g.o), {'r': math.max(10, g.acc / mpp), 'c': _rt, 'op': .13, 'sop': 0, 'z': 40}));
      }
      if (g.h != null) _lastH = g.h!;
      if (nav) {
        // navigating: your vehicle, pointing the way you go
        me.add(_pt(LL(g.a, g.o), {'h': g.h ?? _lastH, 'ic': a.navIcon()}));
      } else if (g.h != null) {
        // direction known (you have moved a little): arrow pointing that way
        me.add(_pt(LL(g.a, g.o), {'h': g.h, 'ic': 'nav-arrow'}));
      } else {
        pts.add(_pt(LL(g.a, g.o), {'r': 9, 'c': _rt, 'sw': 3, 'z': 41}));
      }
    }
    // Only send what changed: typing in the search box (and other UI updates) notifies the app on every
    // key press, and re-sending unchanged lines / markers made the map flicker.
    final src = {'lines': lines, 'pts': pts, 'bub': bub, 'cone': cone, 'me': me};
    for (final e in src.entries) {
      final fc = {'type': 'FeatureCollection', 'features': e.value};
      final sig = deepHash(fc); // a number per source, not the whole GeoJSON text kept in memory
      if (_sent[e.key] == sig) continue;
      try {
        await m.setGeoJsonSource(e.key, fc);
        _sent[e.key] = sig;
      } catch (_) {}
    }
  }

  /// The first [s] metres of [p] (the part of the road you have already driven).
  static List<LL> _travelled(Leg p, double s) {
    final cum = p.cum;
    if (cum == null || cum.length != p.pts.length || s <= 0) return const [];
    final out = <LL>[p.pts.first];
    for (var i = 1; i < p.pts.length; i++) {
      if (cum[i] <= s) {
        out.add(p.pts[i]);
        continue;
      }
      final seg = cum[i] - cum[i - 1];
      final t = seg > 0 ? (s - cum[i - 1]) / seg : 0.0;
      final a0 = p.pts[i - 1], b0 = p.pts[i];
      out.add(LL(a0.a + (b0.a - a0.a) * t, a0.o + (b0.o - a0.o) * t));
      break;
    }
    return out;
  }

  /// What each map source currently shows (cleared when the style reloads).
  final Map<String, int> _sent = {};

  /// Where to put a route's time bubble: the point furthest from the other routes.
  LL? _bubbleAt(List<RouteAlt> al, int k) {
    final a = al[k];
    if (a.pts.length < 2) return null;
    LL? best;
    var bs = -1.0;
    for (var f = .1; f <= .9; f += .05) {
      final q = a.pts[((a.pts.length - 1) * f).floor()];
      var dmin = 1e9;
      for (var j = 0; j < al.length; j++) {
        if (j == k) continue;
        final b = al[j];
        final st = math.max(1, b.pts.length ~/ 200);
        for (var i = 0; i < b.pts.length; i += st) {
          final d = havLL(b.pts[i], q);
          if (d < dmin) dmin = d;
        }
      }
      if (dmin > bs) {
        bs = dmin;
        best = q;
      }
    }
    return best;
  }

  // ---------------- camera ----------------
  void _cam() {
    final r = app.camReq.value;
    final m = c;
    if (r == null || m == null) return;
    if (r.fit != null && r.fit!.isNotEmpty) {
      final p = r.fit!;
      var a0 = 90.0, a1 = -90.0, o0 = 180.0, o1 = -180.0;
      for (final q in p) {
        a0 = math.min(a0, q.a);
        a1 = math.max(a1, q.a);
        o0 = math.min(o0, q.o);
        o1 = math.max(o1, q.o);
      }
      if ((a1 - a0).abs() < .002 && (o1 - o0).abs() < .002) {
        m.animateCamera(CameraUpdate.newLatLngZoom(LatLng((a0 + a1) / 2, (o0 + o1) / 2), 14));
        return;
      }
      final h = MediaQuery.sizeOf(context).height;
      m.animateCamera(CameraUpdate.newLatLngBounds(
          LatLngBounds(southwest: LatLng(a0, o0), northeast: LatLng(a1, o1)),
          left: 50,
          top: 150,
          right: 70,
          bottom: math.min(widget.bottomPad, h * .5) + 30));
      return;
    }
    if (r.bearing != null || r.tilt != null) {
      final cp = m.cameraPosition;
      final tgt = r.center != null ? LatLng(r.center!.a, r.center!.o) : (cp?.target ?? const LatLng(22.5, 79));
      m.animateCamera(CameraUpdate.newCameraPosition(CameraPosition(
          target: tgt, zoom: r.zoom ?? cp?.zoom ?? 15, bearing: r.bearing ?? cp?.bearing ?? 0, tilt: r.tilt ?? cp?.tilt ?? 0)));
      return;
    }
    if (r.center != null) {
      final ll = LatLng(r.center!.a, r.center!.o);
      m.animateCamera(r.zoom != null ? CameraUpdate.newLatLngZoom(ll, r.zoom!) : CameraUpdate.newLatLng(ll));
    }
  }

  void zoomBy(double d) => c?.animateCamera(d > 0 ? CameraUpdate.zoomIn() : CameraUpdate.zoomOut());

  // ---------------- taps ----------------
  Future<void> _onClick(math.Point<double> pt, LatLng ll) async {
    final a = app;
    if (_moved > 6) return;
    if (a.sugMode) {
      a.pinPt = Pin(ll.latitude, ll.longitude);
      a.notify();
      return;
    }
    if (a.picking) {
      a.setStartAt(LL(ll.latitude, ll.longitude));
      return;
    }
    final m = c;
    if (m == null) return;
    try {
      final f = await m.queryRenderedFeaturesInRect(
          Rect.fromCenter(center: Offset(pt.x, pt.y), width: 36, height: 36), ['s-bub', 'c-main', 'l-solid'], null);
      int? alt, place;
      String? extra;
      for (final x in f) {
        final p = asMap(asMap(x)['properties']);
        final kind = toS(p['kind']);
        if ((kind == 'bub' || kind == 'alt') && alt == null) alt = toI(p['k']);
        if (kind == 'place' && place == null) place = toI(p['i']);
        if (kind.contains(':') && extra == null) extra = kind;
      }
      if (extra != null && MapExtras.onTap != null) {
        MapExtras.onTap!(extra);
        return;
      }
      if (alt != null && a.route != null && alt != a.route!.sel) {
        a.clearPick();
        a.pickAlt(alt);
        return;
      } else if (place != null) {
        a.clearPick();
        if (a.tab != 'todo') a.setTab('todo');
        a.selected = place;
        a.render();
        a.showDetail(place);
        return;
      }
    } catch (_) {}
    // a name drawn by the map itself (shop, hospital, temple, village, park…): card with a Route button
    final hit = await _nameAt(m, pt, ll);
    if (hit != null) {
      a.pickOnMap(hit.n, hit.kind, hit.ll);
    } else if (a.mapPick != null) {
      a.clearPick(); // a tap on the map closes the open card…
    } else {
      _dropPin(ll); // …otherwise it drops a pin there, with a Route button
    }
  }

  /// A point anywhere on the map (tap on an empty spot, or long-press anywhere).
  void _dropPin(LatLng ll) {
    final a = app;
    if (a.sugMode || a.picking || a.navOn) return;
    a.pickOnMap('${ll.latitude.toStringAsFixed(5)}, ${ll.longitude.toStringAsFixed(5)}', 'Dropped pin', LL(ll.latitude, ll.longitude));
  }

  static const _nameLayers = [
    'poi-name-14', 'poi-name-15', 'poi-name-16', 'poi-dot-14', 'poi-dot-15', 'poi-dot-16',
    'park-name', 'peak-name', 'airport-name', 'water-name', 'place-town', 'place-small', 'place-state',
  ];

  Future<({String n, String kind, LL ll})?> _nameAt(MapLibreMapController m, math.Point<double> pt, LatLng ll) async {
    List<dynamic> f = const [];
    final r = Rect.fromCenter(center: Offset(pt.x, pt.y), width: 44, height: 44);
    try {
      f = await m.queryRenderedFeaturesInRect(r, _nameLayers, null);
    } catch (_) {
      // a style without some of these layers (e.g. Satellite): just the town and village names
      try {
        f = await m.queryRenderedFeaturesInRect(r, ['place-town', 'place-small'], null);
      } catch (_) {}
    }
    for (final x in f) {
      final o = asMap(x);
      final p = asMap(o['properties']);
      final n = toS(p['name:en']).isNotEmpty ? toS(p['name:en']) : (toS(p['name:latin']).isNotEmpty ? toS(p['name:latin']) : toS(p['name']));
      if (n.isEmpty) continue;
      final g = asMap(o['geometry']);
      var at = LL(ll.latitude, ll.longitude);
      if (toS(g['type']) == 'Point') {
        final c = asList(g['coordinates']);
        if (c.length >= 2) at = LL(toD(c[1]), toD(c[0]));
      }
      final k = (toS(p['subclass']).isNotEmpty ? toS(p['subclass']) : toS(p['class'])).replaceAll('_', ' ');
      return (n: n, kind: k, ll: at);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        _down = e.position;
        _moved = 0;
      },
      onPointerMove: (e) {
        if (_down == null) return;
        _moved = math.max(_moved, (e.position - _down!).distance);
        if (_moved > 6) app.mapMovedByUser();
      },
      onPointerUp: (_) => _down = null,
      child: MapLibreMap(
        key: ValueKey(_mapGen),
        // Android: the map is a real Android view placed under Flutter's panel and buttons (Hybrid Composition).
        // Flutter's default copies the map through a hidden screen ("Virtual Display"); on this phone that left
        // a black map, old copies of the panel while dragging, and a grey veil until the app was reopened.
        androidView: const AndroidMapView(
          surface: AndroidMapSurface.surfaceView,
          composition: AndroidComposition.hybridComposition,
        ),
        styleString: _created,
        initialCameraPosition: _lastCam ?? const CameraPosition(target: LatLng(22.5, 79), zoom: 3.8),
        trackCameraPosition: true,
        featureTapsTriggersMapClick: true,
        compassEnabled: true,
        rotateGesturesEnabled: true,
        tiltGesturesEnabled: MapStyle.terrain(), // two-finger tilt to see the hills
        attributionButtonPosition: AttributionButtonPosition.bottomLeft,
        onMapCreated: (ctl) {
          c = ctl;
          ready = false;
          _sent.clear();
        },
        onStyleLoadedCallback: _onStyle,
        onMapClick: _onClick,
        onMapLongClick: (pt, ll) => _dropPin(ll),
        onCameraIdle: () {
          _saveCam();
          if (app.trk.on || app.pinPt != null) _sync();
        },
      ),
    );
  }
}

/// Map-type options persisted like the web app.
void setLyr(String v) => Store.lsSet('lyr', v);
