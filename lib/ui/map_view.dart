import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../core/config.dart';
import '../core/crossings.dart';
import '../core/log.dart';
import '../core/models.dart';
import '../core/simplify.dart';
import '../core/store.dart';
import '../core/util.dart';
import '../services/crossings.dart';
import '../services/friends.dart';
import '../services/map_extras.dart';
import '../services/map_places.dart';
import '../services/map_style.dart';
import '../services/net.dart';
import '../state/app_state.dart';
import 'bike_icons.dart';
import 'common.dart';
import 'vehicle_sprites.dart';

const _rt = '#1a73e8', _vc = '#8a939c';

/// The map: raster tiles (Esri / TomTom) + everything the app draws (routes, numbered places, you).
class TgMap extends StatefulWidget {
  final double bottomPad;

  /// The space covered by the panel right now (bottom on phones, left on wide screens), so a fitted
  /// route or trip is never hidden under it. Read only when the camera is fitted (no rebuilds while dragging).
  final EdgeInsets Function()? padFn;
  const TgMap({super.key, this.bottomPad = 200, this.padFn});
  @override
  State<TgMap> createState() => TgMapState();
}

class TgMapState extends State<TgMap> with SingleTickerProviderStateMixin {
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
    c?.removeListener(_camMoved);
    _tk.dispose();
    _pose.dispose();
    super.dispose();
  }

  // ---------------- smooth vehicle + camera while navigating (like Google Maps) ----------------
  // The GPS gives a fix about once a second. Instead of jumping there, the vehicle drives along the road from where
  // it is drawn to the new fix over the time until the next one, following every bend, at screen speed. The camera
  // moves with it in the same frame and turns a moment later than the vehicle: going into a bend you see the vehicle
  // turn first (a bike leans into it too), then the map comes round until the road ahead is up again.
  // While following you, the 3D vehicle is drawn over the map by Flutter (VehiclePainter) at the point where the map keeps
  // your position: it never trembles against the moving map. When you look around the map, it is an icon on the map.
  late final Ticker _tk = createTicker(_tick);
  ({double a, double o, double h})? _pFrom, _pTo, _pNow;
  String _ic = 'nav-car';
  int _t0 = 0, _lastFix = 0, _lastPush = 0, _lastTail = 0;
  double _dur = 1000;
  bool _pushing = false; // an icon / line update is on its way to the map
  int _moves = 0; // camera moves on their way
  final _pose = VehiclePose();
  // driving along this road: now at _s metres with _v m/s, the last fix was at _s1; null: straight from fix to fix
  Leg? _path;
  double _s1 = 0, _s = 0, _v = 0;
  // the direction the vehicle is drawn in, the camera's, and how far the bike leans (degrees, + = right)
  double _veh = 0, _camB = 0, _lean = 0, _rate = 0;
  bool _camOn = false; // the camera direction is ours (following you)
  // the road driven since the grey line was last drawn (see _sync): drawn right up to the vehicle
  double _greyTo = 0;
  Leg? _greyLeg;
  // following camera: zoom / tilt we glide towards, and where they are now
  bool _fol = false;
  double? _fz, _ft, _cz, _ct;
  int _holdUntil = 0;

  static double _lerpH(double a, double b, double f) => (a + angTurn(a, b) * f + 360) % 360; // the short way round

  /// The part of the way to go in [ms] for a movement that takes about [tau] ms, the same at any frame rate.
  static double _ease(num ms, double tau) => 1 - math.exp(-ms / tau);

  /// The point [s] metres along [p].
  static LL _along(Leg p, double s) {
    final c = p.cum!;
    if (s <= 0) return p.pts.first;
    if (s >= c.last) return p.pts.last;
    var lo = 1, hi = c.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (c[mid] < s) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final seg = c[lo] - c[lo - 1], t = seg > 0 ? (s - c[lo - 1]) / seg : 0.0;
    final a = p.pts[lo - 1], b = p.pts[lo];
    return LL(a.a + (b.a - a.a) * t, a.o + (b.o - a.o) * t);
  }

  /// A new fix for the vehicle while navigating. [leg], [s]: the road it is on and how far along (null: off the road).
  void _animTo(double a, double o, double h, String ic, Leg? leg, double s) {
    final t = _pTo;
    if (t != null && t.a == a && t.o == o && t.h == h && ic == _ic) return; // nothing new
    final now = DateTime.now().millisecondsSinceEpoch;
    if (ic != _ic) {
      _ic = ic;
      _lastSig = '';
    }
    if (leg != null && leg.cum?.length != leg.pts.length) leg = null;
    final cur = _pNow;
    // where the vehicle is drawn now, on this road
    final from = cur == null ? s : (identical(leg, _path) ? _s : s - hav(cur.a, cur.o, a, o) * 1000);
    final to = (a: a, o: o, h: h);
    // first fix, or a jump (re-route, GPS back after a tunnel): go straight there
    if (cur == null || hav(cur.a, cur.o, a, o) * 1000 > 250) {
      _pFrom = _pTo = _pNow = to;
      _s = s;
      _veh = h;
      _lean = _rate = 0;
      _v = app.trk.spd;
      _dur = 1;
    } else {
      _pFrom = cur;
      _pTo = to;
      _s = math.max(0, from);
      // glide over about the time between fixes (a little longer, so it never stops and starts)
      _dur = ((now - _lastFix) * 1.1).clamp(300, 1800).toDouble();
    }
    _s1 = s;
    // much further along or back on the same road (a loop): not along the road, straight there
    _path = leg != null && (_s1 - _s).abs() <= 300 ? leg : null;
    _lastFix = now;
    _t0 = now;
    _run();
  }

  void _run() {
    if (_tk.isActive) return;
    _lastPush = DateTime.now().millisecondsSinceEpoch - 16;
    _tk.start();
  }

  void _stopAnim() {
    if (_tk.isActive) _tk.stop();
    _pFrom = _pTo = _pNow = null;
    _path = _greyLeg = null;
    _lean = _rate = _v = 0;
    _fol = _camOn = false;
    _pose.set(null, 0, 0);
    _lastSig = '';
    _sent.remove('me'); // the normal drawing takes the vehicle back
    c?.setGeoJsonSource('tail', _none).catchError((_) {});
  }

  static const _none = {'type': 'FeatureCollection', 'features': <dynamic>[]};
  String _lastSig = '';

  /// The map was moved or turned by hand: the vehicle is an icon on the map, seen from that side (see _iconFor).
  void _camMoved() {
    if (_pTo != null && !_tk.isActive && !(_fol && app.trk.follow)) _run();
  }

  void _tick(Duration _) {
    final m = c, to = _pTo, from = _pFrom;
    if (m == null || !ready || to == null || from == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastPush < 6 || _moves > 1) return; // every screen frame, unless the map can't keep up
    final ms = math.min(now - _lastPush, 100);
    _lastPush = now;
    final f = ((now - _t0) / _dur).clamp(0.0, 1.0);
    final p = _path;
    LL at;
    double h;
    var still = f >= 1;
    if (p != null) {
      // Where you should be by now: the last fix, and on from there at your speed until the next one is due (every 5 m or
      // every second). The vehicle steers its own speed towards that, so it speeds up and slows down like a real one instead of
      // changing pace at every fix; and it never rolls backwards.
      final spd = app.trk.spd;
      final due = spd > 0 ? (6000 / spd).clamp(1200, 2600) : 0; // ms
      final err = _s1 + spd * math.min(now - _t0, due) / 1000 - _s;
      final on = now - _t0 < due ? spd : 0.0; // no fix when one was due: you are stopping
      final want = math.max(0.0, err > 40 ? err * 1.5 : math.min(on + err * .5, spd * 1.7 + 5));
      _v += (want - _v) * _ease(ms, 450);
      if (want < .05 && _v < .05) _v = 0;
      _s = math.min(p.len, _s + _v * ms / 1000);
      still = _v == 0 && want < .05 || _s >= p.len;
      at = _along(p, _s);
      // the direction of the road under the vehicle and just ahead: further ahead the faster you go
      final b0 = _along(p, _s - 5), b1 = _along(p, _s + 7 + math.min(spd, 25) * .4);
      h = havLL(b0, b1) * 1000 > 1 ? bearing(b0, b1) : to.h;
    } else {
      at = LL(from.a + (to.a - from.a) * f, from.o + (to.o - from.o) * f);
      h = to.h;
    }
    _pNow = (a: at.a, o: at.o, h: h);
    // the vehicle steers into the new direction
    final v0 = _veh;
    _veh = _lerpH(_veh, h, _ease(ms, 220));
    // a rider leans with speed × how fast the bike turns, like in real life
    _rate += (angTurn(v0, _veh) * 1000 / ms - _rate) * _ease(ms, 300);
    final lean = math.atan(app.trk.spd * _rate * math.pi / 180 / 9.81) * 180 / math.pi * 1.3;
    _lean += (lean.clamp(-VehicleSprites.maxLean, VehicleSprites.maxLean) - _lean) * _ease(ms, 280);

    final hold = now < _holdUntil; // the flight to you (start, re-centre) is still going on
    final follow = _fol && app.trk.follow && !hold;
    final mapB = m.cameraPosition?.bearing ?? 0;
    if (follow) {
      if (!_camOn) _camB = mapB;
      _camB = _lerpH(_camB, _veh, _ease(ms, 900));
      // in a tight turn (a U-turn) the map keeps up, so you never see the vehicle from the front
      final lag = angTurn(_camB, _veh);
      if (lag.abs() > VehicleSprites.maxYaw) _camB = (_veh - lag.sign * VehicleSprites.maxYaw + 360) % 360;
      _cz = _cz == null || _fz == null ? _fz : _cz! + (_fz! - _cz!) * _ease(ms, 400); // zoom / tilt ease in, never jump
      _ct = _ct == null || _ft == null ? _ft : _ct! + (_ft! - _ct!) * _ease(ms, 400);
    }
    _camOn = follow;
    final yaw = angTurn(follow ? _camB : mapB, _veh); // + = turned to the right on the screen
    final settled = !hold && still && angDiff(_veh, h) < .3 && _lean.abs() < .3 &&
        (!follow || angDiff(_camB, _veh) < .3 && ((_fz ?? 0) - (_cz ?? 0)).abs() < .01 && ((_ft ?? 0) - (_ct ?? 0)).abs() < .1);

    final v = _v3(_ic);
    final over = follow && v != null && _loaded.contains(v); // drawn over the map, not on it
    if (over) _pose.set(v, yaw, VehicleSprites.isBike(v) ? _lean : 0);
    Map<String, dynamic> props;
    if (v != null && _loaded.contains(v)) {
      props = {'v3': 1, 'ic': over ? '' : _iconFor(v, yaw)};
    } else {
      if (v != null) _loadV3(v);
      props = {'h': _veh, 'ic': v == null ? _ic : (v.startsWith('bike') ? 'nav-bike' : 'nav-car')};
    }
    if (follow) {
      _moves++;
      Future<void>.value(m.moveCamera(CameraUpdate.newCameraPosition(CameraPosition(
              target: LatLng(at.a, at.o), zoom: _cz ?? m.cameraPosition?.zoom ?? 16, bearing: _camB, tilt: _ct ?? 55))))
          .catchError((_) {})
          .whenComplete(() => _moves--);
    }
    // The icon on the map (when it is not drawn over it) and the road driven since the last full drawing, grey right up to the
    // vehicle. Under the vehicle nobody sees the last metre: the line alone needs only ten updates a second.
    if (!_pushing && (!over || settled || now - _lastTail > 100 || _lastSig == '')) {
      final tail = p != null && identical(p, _greyLeg) && _s > _greyTo ? _between(p, _greyTo, _s) : const <LL>[];
      final sig = '${at.a},${at.o},${over ? '' : props},${tail.length}';
      if (sig != _lastSig) {
        _lastSig = sig;
        _lastTail = now;
        _pushing = true;
        Future.wait(<Future<void>>[
          m.setGeoJsonSource('me', over ? _none : {
            'type': 'FeatureCollection',
            'features': [_pt(at, props)]
          }),
          m.setGeoJsonSource('tail', tail.length < 2 ? _none : {
            'type': 'FeatureCollection',
            'features': [_grey(tail)]
          }),
        ]).catchError((_) => <void>[]).whenComplete(() {
          _pushing = false;
          // the icon is on the map now: the one drawn over it can go (not before, or it would blink)
          if (!over && _pTo != null) _pose.set(null, 0, 0);
        });
      }
    }
    if (settled && !_pushing) _tk.stop();
  }

  /// The road already driven: grey.
  Map<String, dynamic> _grey(List<LL> pts) {
    final dark = MapStyle.darkBase(TG.light);
    return _line(pts, dark ? '#5f6b7a' : '#a6adb4', 6, 1, cas: true, z: 8, cc: dark ? '#3a4452' : '#7d858d');
  }

  /// The road [p] from [s0] to [s1] metres.
  static List<LL> _between(Leg p, double s0, double s1) {
    final c = p.cum!;
    var lo = 0, hi = c.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (c[mid] <= s0) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return [
      _along(p, s0),
      for (var i = lo; i < c.length && c[i] < s1; i++) p.pts[i],
      _along(p, s1),
    ];
  }

  // ---- the 3D vehicles ----
  /// The 3D vehicle ('car_black', 'bike_red'…) of a map icon ('nav-car-c1'); null for the simple icons.
  static final _v3s = {
    for (final b in VehicleIcons.bikes) 'nav-bike-${b.$1}': b.$2.split('/').last.split('.').first,
    for (final x in VehicleIcons.cars) 'nav-car-${x.$1}': x.$2.split('/').last.split('.').first,
  };
  static String? _v3(String ic) => _v3s[ic];
  final _loaded = <String>{}, _loading = <String>{};

  /// Reads the pictures of vehicle [v] and gives its icon to the map (the simple icon is shown until then).
  Future<void> _loadV3(String v) async {
    final m = c;
    if (m == null || _loaded.contains(v) || !_loading.add(v)) return;
    final seq = _styleLoads;
    try {
      _dpr = kIsWeb ? 1.0 : MediaQuery.devicePixelRatioOf(context); // the map counts real pixels on a phone
      final png = await VehicleSprites.icon(v, _dpr, 0);
      if (seq != _styleLoads) return; // the map was drawn anew meanwhile
      await m.addImage('v3-$v-0', png);
      if (seq == _styleLoads) {
        _loaded.add(v);
        _icons['v3-$v-0'] = true;
        _lastSig = '';
        if (_pTo != null) _run();
      }
    } catch (e) {
      Log.add('map: vehicle $v not loaded ($e)'); // the simple icon stays; tried again when the map is drawn anew
    }
  }

  double _dpr = 1;

  /// The icons given to the map: true = there, false = on its way.
  final _icons = <String, bool>{};
  String _lastIcon = '';

  /// The map icon of [v] turned [yaw] degrees on the screen, while you look around the map. Each direction (every 10
  /// degrees) is given to the map when it is first needed; until it is there, the one before is shown.
  String _iconFor(String v, double yaw) {
    final d = ((yaw + 360) % 360 / 10).round() % 36 * 10, k = 'v3-$v-$d';
    final m = c, seq = _styleLoads;
    if (_icons[k] == true) return _lastIcon = k;
    if (m != null && !_icons.containsKey(k)) {
      _icons[k] = false;
      VehicleSprites.icon(v, _dpr, d * 1.0).then((png) async {
        if (seq != _styleLoads) return;
        await m.addImage(k, png);
        if (seq != _styleLoads) return;
        _icons[k] = true;
        if (_pTo != null) _run();
      }).catchError((e) => Log.add('map: icon $k not added ($e)'));
    }
    return _lastIcon.startsWith('v3-$v-') ? _lastIcon : 'v3-$v-0';
  }

  int _styleLoads = 0;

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
      } catch (e) {
        Log.add('map: setStyle failed ($e) - new map');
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
    // the map is under another tab: nothing to draw now (it is brought up to date when the Map tab opens again)
    if (app.curTab != 'map' && !app.navOn) return;
    if (_key() != styleKey) {
      _restyle();
      return;
    }
    _deb?.cancel();
    _deb = Timer(const Duration(milliseconds: 30), _sync);
  }

  Future<void> _onStyle() async {
    final m = c;
    Log.add('map: style loaded${m == null ? ' (no map yet)' : ''}');
    if (m == null) return;
    _sent.clear();
    _styleLoads++;
    _moves = 0;
    _icons.clear();
    _lastIcon = '';
    _loaded.clear();
    _loading.clear();
    _lastSig = '';
    _greyLeg = null;
    _navInset = false; // a new map starts without the navigation offset
    final empty = {'type': 'FeatureCollection', 'features': <dynamic>[]};
    try {
      await m.addGeoJsonSource('xroads', empty);
      await m.addGeoJsonSource('lines', empty);
      await m.addGeoJsonSource('tail', empty);
      await m.addGeoJsonSource('pts', empty);
      await m.addGeoJsonSource('bub', empty);
      await m.addGeoJsonSource('cone', empty);
      await m.addGeoJsonSource('me', empty);
      await m.addFillLayer('cone', 'cone', const FillLayerProperties(fillColor: _rt, fillOpacity: .35));
      // widths grow with zoom like the roads do, so the route covers its road (like Google Maps)
      List<dynamic> zw(num add) => [
            'interpolate', ['exponential', 1.5], ['zoom'],
            8, ['+', ['*', ['get', 'w'], .7], add * .6],
            13, ['+', ['get', 'w'], add],
            16, ['+', ['*', ['get', 'w'], 1.7], add * 1.3],
            18, ['+', ['*', ['get', 'w'], 2.8], add * 1.6],
          ];
      // road crossings learned from driving, drawn like the map's own roads (under the route)
      for (final (id, cas, w) in const [('x-case', 1, [14, 5, 16, 11, 18, 22]), ('x-road', 0, [14, 3, 16, 8, 18, 18])]) {
        await m.addLineLayer(
            'xroads',
            id,
            LineLayerProperties(
                lineColor: ['get', 'c'],
                lineWidth: ['interpolate', ['linear'], ['zoom'], ...w],
                lineCap: cas == 1 ? 'butt' : 'round'),
            minzoom: 14,
            filter: ['==', ['get', 'cas'], cas]);
      }
      await m.addLineLayer(
          'lines',
          'l-casing',
          LineLayerProperties(
              lineColor: ['coalesce', ['get', 'cc'], '#ffffff'],
              lineWidth: zw(4),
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
              lineWidth: zw(0),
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
      // the last few metres driven, up to the vehicle (moves with it)
      for (final (id, col, add) in const [('t-casing', 'cc', 4), ('t-solid', 'c', 0)]) {
        await m.addLineLayer('tail', id,
            LineLayerProperties(lineColor: ['get', col], lineWidth: zw(add), lineJoin: 'round', lineCap: 'butt'));
      }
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
              // the bike a little bigger than the other vehicles
              iconSize: [
                'interpolate', ['linear'], ['zoom'],
                10, ['match', ['get', 'ic'], 'nav-arrow', .45, 'nav-bike', 1.0, .8],
                16, ['match', ['get', 'ic'], 'nav-arrow', .5, 'nav-bike', 1.25, 1.0],
                19, ['match', ['get', 'ic'], 'nav-arrow', .55, 'nav-bike', 1.5, 1.2],
              ],
              iconRotate: ['get', 'h'],
              iconRotationAlignment: 'map',
              // faces the screen on the tilted map (not squashed flat), turning with the road
              iconPitchAlignment: 'viewport',
              iconAllowOverlap: true,
              iconIgnorePlacement: true),
          filter: ['!', ['has', 'v3']]);
      // the 3D car / bike while you look around the map: upright on the screen
      await m.addSymbolLayer(
          'me',
          's-me3',
          SymbolLayerProperties(
              iconImage: ['get', 'ic'],
              iconSize: ['interpolate', ['linear'], ['zoom'], 10, .7, 16, 1.0],
              iconRotationAlignment: 'viewport',
              iconPitchAlignment: 'viewport',
              iconAllowOverlap: true,
              iconIgnorePlacement: true),
          filter: ['has', 'v3']);
      ready = true;
      _sync();
      final v = _v3(app.navIcon());
      if (v != null) _loadV3(v); // ready before you start navigating
      // the map was re-created while following you: zoom back in on you
      if (app.trk.on && app.trk.follow) Future.microtask(app.recentre);
    } catch (_) {}
  }

  double _lastH = 0;
  bool _navInset = false;

  /// Where the map keeps your position while navigating, on a map of size [z] (see [_insets]).
  Offset _youAt(Size z) {
    final top = MediaQuery.sizeOf(context).height * .38;
    return Offset(z.width / 2, top + (z.height - top - 90) / 2);
  }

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
  /// Drawn like real vehicles (body, glass, wheels, lights, shading) instead of flat shapes.
  static Future<Uint8List> _vehPng(String k) async {
    const s = 128.0;
    final rec = ui.PictureRecorder();
    final cv = Canvas(rec);
    switch (k) {
      case 'nav-car':
        _drawCar(cv, s);
      case 'nav-bike':
        _drawBike(cv, s);
      case 'nav-train':
        _drawTrain(cv, s);
      case 'nav-flight':
        _drawPlane(cv, s);
      default:
        _drawBus(cv, s);
    }
    final img = await rec.endRecording().toImage(s.toInt(), s.toInt());
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return bd!.buffer.asUint8List();
  }

  static Paint _fill(Color c) => Paint()..color = c;
  static Paint _shade(Rect r, List<Color> cs, {bool across = true}) => Paint()
    ..shader = ui.Gradient.linear(across ? r.centerLeft : r.topCenter, across ? r.centerRight : r.bottomCenter, cs,
        cs.length == 3 ? const <double>[0, .5, 1] : null);
  static void _shadow(Canvas cv, Path p) => cv.drawPath(
      p.shift(const Offset(0, 5)),
      Paint()
        ..color = const Color(0x70000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
  static void _outline(Canvas cv, Path p, [double w = 4]) => cv.drawPath(
      p,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = w
        ..strokeJoin = StrokeJoin.round);

  /// A blue saloon car from above: wheels, mirrors, glass, roof, head- and tail-lights.
  static void _drawCar(Canvas cv, double s) {
    final r = Rect.fromLTRB(s * .31, s * .08, s * .69, s * .92);
    final body = Path()..addRRect(RRect.fromRectAndCorners(r,
        topLeft: Radius.circular(s * .13), topRight: Radius.circular(s * .13),
        bottomLeft: Radius.circular(s * .09), bottomRight: Radius.circular(s * .09)));
    _shadow(cv, body);
    // wheels peeking out at the sides
    final tyre = _fill(const Color(0xFF1C1C1C));
    for (final y in [s * .22, s * .70]) {
      cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(s * .285, y, s * .05, s * .14), const Radius.circular(3)), tyre);
      cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(s * .665, y, s * .05, s * .14), const Radius.circular(3)), tyre);
    }
    _outline(cv, body);
    cv.drawPath(body, _shade(r, const [Color(0xFF0D47A1), Color(0xFF2F80ED), Color(0xFF0D47A1)]));
    // bonnet crease lines
    final crease = Paint()
      ..color = const Color(0x33FFFFFF)
      ..strokeWidth = 1.5;
    cv.drawLine(Offset(s * .42, s * .12), Offset(s * .43, s * .31), crease);
    cv.drawLine(Offset(s * .58, s * .12), Offset(s * .57, s * .31), crease);
    // windscreen, roof, rear window
    final glass = _shade(Rect.fromLTRB(s * .33, s * .31, s * .67, s * .44), const [Color(0xFF263238), Color(0xFF90A4AE)], across: false);
    cv.drawPath(
        Path()
          ..moveTo(s * .35, s * .43)
          ..quadraticBezierTo(s * .50, s * .28, s * .65, s * .43)
          ..lineTo(s * .62, s * .47)
          ..lineTo(s * .38, s * .47)
          ..close(),
        glass);
    final roof = Rect.fromLTRB(s * .37, s * .47, s * .63, s * .70);
    cv.drawRRect(RRect.fromRectAndRadius(roof, Radius.circular(s * .04)),
        _shade(roof, const [Color(0xFF1565C0), Color(0xFF64A8FF), Color(0xFF1565C0)]));
    cv.drawPath(
        Path()
          ..moveTo(s * .38, s * .71)
          ..lineTo(s * .62, s * .71)
          ..lineTo(s * .64, s * .79)
          ..quadraticBezierTo(s * .50, s * .83, s * .36, s * .79)
          ..close(),
        _fill(const Color(0xFF37474F)));
    // side windows
    final side = _fill(const Color(0xFF455A64));
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(s * .335, s * .48, s * .36, s * .69), const Radius.circular(2)), side);
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(s * .64, s * .48, s * .665, s * .69), const Radius.circular(2)), side);
    // mirrors
    final body2 = _fill(const Color(0xFF1565C0));
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(s * .255, s * .40, s * .06, s * .035), const Radius.circular(3)), body2);
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(s * .685, s * .40, s * .06, s * .035), const Radius.circular(3)), body2);
    // headlights (front) and tail-lights (back)
    final head = _fill(const Color(0xFFFFF8D0));
    cv.drawOval(Rect.fromCenter(center: Offset(s * .385, s * .115), width: s * .08, height: s * .035), head);
    cv.drawOval(Rect.fromCenter(center: Offset(s * .615, s * .115), width: s * .08, height: s * .035), head);
    final tail = _fill(const Color(0xFFE53935));
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(s * .335, s * .895, s * .09, s * .02), const Radius.circular(2)), tail);
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(s * .575, s * .895, s * .09, s * .02), const Radius.circular(2)), tail);
  }

  /// A sports bike with its rider tucked in, from above: red fairing with a white stripe and tinted screen,
  /// LED headlights, low clip-on bars, wide rear tyre, silver exhaust, pointed tail with tail-light, and the
  /// rider in black leathers leaning over the tank (white helmet, dark visor, red stripe).
  static void _drawBike(Canvas cv, double s) {
    Path fairing() => Path()
      ..moveTo(s * .5, s * .13)
      ..cubicTo(s * .56, s * .14, s * .62, s * .22, s * .63, s * .32)
      ..cubicTo(s * .63, s * .38, s * .60, s * .42, s * .58, s * .44)
      ..lineTo(s * .42, s * .44)
      ..cubicTo(s * .40, s * .42, s * .37, s * .38, s * .37, s * .32)
      ..cubicTo(s * .38, s * .22, s * .44, s * .14, s * .5, s * .13)
      ..close();
    Path tail() => Path()
      ..moveTo(s * .43, s * .60)
      ..lineTo(s * .57, s * .60)
      ..cubicTo(s * .57, s * .72, s * .54, s * .82, s * .5, s * .88)
      ..cubicTo(s * .46, s * .82, s * .43, s * .72, s * .43, s * .60)
      ..close();
    RRect rr(double l, double t, double r, double b, double rad) =>
        RRect.fromRectAndRadius(Rect.fromLTRB(s * l, s * t, s * r, s * b), Radius.circular(s * rad));
    final frontTyre = rr(.465, .03, .535, .20, .03), rearTyre = rr(.43, .78, .57, .97, .05);
    final shape = Path()
      ..addRRect(frontTyre)
      ..addPath(fairing(), Offset.zero)
      ..addRRect(rr(.325, .35, .675, .39, .02))
      ..addOval(Rect.fromLTRB(s * .33, s * .36, s * .67, s * .66))
      ..addPath(tail(), Offset.zero)
      ..addRRect(rearTyre);
    _shadow(cv, shape);
    _outline(cv, shape, 5);
    const rubber = [Color(0xFF111111), Color(0xFF3A3A3A), Color(0xFF111111)];
    const red = [Color(0xFFB71C1C), Color(0xFFFF5252), Color(0xFFB71C1C)];
    cv.drawRRect(rearTyre, _shade(rearTyre.outerRect, rubber));
    cv.drawRRect(frontTyre, _shade(frontTyre.outerRect, rubber));
    // exhaust on the right
    final pipe = rr(.565, .70, .615, .86, .02);
    cv.drawRRect(pipe, _shade(pipe.outerRect, const [Color(0xFF9E9E9E), Color(0xFFF5F5F5), Color(0xFF9E9E9E)]));
    // fairing, its stripe, the tinted screen and the LED headlights
    cv.drawPath(fairing(), _shade(Rect.fromLTRB(s * .37, 0, s * .63, s), red));
    cv.drawPath(
        Path()
          ..moveTo(s * .5, s * .135)
          ..lineTo(s * .515, s * .44)
          ..lineTo(s * .485, s * .44)
          ..close(),
        _fill(const Color(0xCCFFFFFF)));
    cv.drawPath(
        Path()
          ..moveTo(s * .42, s * .27)
          ..cubicTo(s * .45, s * .22, s * .55, s * .22, s * .58, s * .27)
          ..lineTo(s * .57, s * .32)
          ..cubicTo(s * .53, s * .30, s * .47, s * .30, s * .43, s * .32)
          ..close(),
        _fill(const Color(0xDD263238)));
    final led = Paint()
      ..color = const Color(0xFFFFF8D0)
      ..strokeWidth = s * .018
      ..strokeCap = StrokeCap.round;
    cv.drawLine(Offset(s * .455, s * .17), Offset(s * .475, s * .155), led);
    cv.drawLine(Offset(s * .545, s * .17), Offset(s * .525, s * .155), led);
    // low clip-on grips
    final grip = _fill(const Color(0xFF212121));
    cv.drawRRect(rr(.33, .355, .395, .385, .012), grip);
    cv.drawRRect(rr(.605, .355, .67, .385, .012), grip);
    // tail cowl with stripe and tail-light
    cv.drawPath(tail(), _shade(Rect.fromLTRB(s * .43, 0, s * .57, s), red));
    cv.drawPath(
        Path()
          ..moveTo(s * .5, s * .62)
          ..lineTo(s * .51, s * .84)
          ..lineTo(s * .49, s * .84)
          ..close(),
        _fill(const Color(0xEEFFFFFF)));
    cv.drawRRect(rr(.475, .855, .525, .875, .008), _fill(const Color(0xFFFF1744)));
    // rider: knees against the tank, back in black leathers with a red stripe, arms to the grips
    final knee = _fill(const Color(0xFF1B1B1B));
    cv.drawOval(Rect.fromLTRB(s * .335, s * .50, s * .395, s * .64), knee);
    cv.drawOval(Rect.fromLTRB(s * .605, s * .50, s * .665, s * .64), knee);
    final back = Rect.fromLTRB(s * .37, s * .40, s * .63, s * .66);
    cv.drawOval(back, _shade(back, const [Color(0xFF101010), Color(0xFF4A4A4A), Color(0xFF101010)]));
    cv.drawLine(Offset(s * .5, s * .42), Offset(s * .5, s * .64),
        Paint()
          ..color = const Color(0xFFE53935)
          ..strokeWidth = s * .03);
    final arm = Paint()
      ..color = const Color(0xFF262626)
      ..strokeWidth = s * .05
      ..strokeCap = StrokeCap.round;
    cv.drawLine(Offset(s * .405, s * .47), Offset(s * .365, s * .375), arm);
    cv.drawLine(Offset(s * .595, s * .47), Offset(s * .635, s * .375), arm);
    // helmet: white with a red stripe and a dark visor looking ahead
    cv.drawOval(Rect.fromLTRB(s * .425, s * .29, s * .575, s * .45),
        Paint()..shader = ui.Gradient.radial(Offset(s * .48, s * .35), s * .09, const [Colors.white, Color(0xFFBDBDBD)]));
    cv.drawRect(Rect.fromLTRB(s * .49, s * .30, s * .51, s * .45), _fill(const Color(0xFFE53935)));
    cv.drawArc(Rect.fromCircle(center: Offset(s * .5, s * .37), radius: s * .07), 205 * math.pi / 180, 130 * math.pi / 180, false,
        Paint()
          ..color = const Color(0xFF102027)
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * .028);
  }

  /// An electric locomotive from above (Indian Railways colours): pantograph, roof equipment, cab glass.
  static void _drawTrain(Canvas cv, double s) {
    final r = Rect.fromLTRB(s * .33, s * .04, s * .67, s * .96);
    final body = Path()
      ..addRRect(RRect.fromRectAndCorners(r,
          topLeft: Radius.circular(s * .12), topRight: Radius.circular(s * .12),
          bottomLeft: Radius.circular(s * .04), bottomRight: Radius.circular(s * .04)));
    _shadow(cv, body);
    _outline(cv, body);
    cv.drawPath(body, _shade(r, const [Color(0xFF8E1B1B), Color(0xFFD84343), Color(0xFF8E1B1B)]));
    // cream stripe along both sides
    final stripe = _fill(const Color(0xFFFFE0B2));
    cv.drawRect(Rect.fromLTRB(s * .345, s * .14, s * .37, s * .94), stripe);
    cv.drawRect(Rect.fromLTRB(s * .63, s * .14, s * .655, s * .94), stripe);
    // cab windscreen (front) and the cab at the back
    cv.drawPath(
        Path()
          ..moveTo(s * .38, s * .17)
          ..quadraticBezierTo(s * .50, s * .07, s * .62, s * .17)
          ..lineTo(s * .62, s * .21)
          ..lineTo(s * .38, s * .21)
          ..close(),
        _fill(const Color(0xFF263238)));
    cv.drawRect(Rect.fromLTRB(s * .39, s * .86, s * .61, s * .89), _fill(const Color(0xFF263238)));
    // grey roof with equipment boxes and a pantograph
    final roof = Rect.fromLTRB(s * .39, s * .24, s * .61, s * .84);
    cv.drawRRect(RRect.fromRectAndRadius(roof, const Radius.circular(4)),
        _shade(roof, const [Color(0xFF616161), Color(0xFFBDBDBD), Color(0xFF616161)]));
    final box = _fill(const Color(0xFF757575));
    for (final y in [.42, .52, .62]) {
      cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(s * .42, s * y, s * .58, s * (y + .07)), const Radius.circular(2)), box);
    }
    final pan = Paint()
      ..color = const Color(0xFF212121)
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke;
    cv.drawPath(
        Path()
          ..moveTo(s * .41, s * .34)
          ..lineTo(s * .50, s * .27)
          ..lineTo(s * .59, s * .34)
          ..moveTo(s * .40, s * .27)
          ..lineTo(s * .60, s * .27),
        pan);
    // headlight
    cv.drawCircle(Offset(s * .5, s * .075), s * .022, _fill(const Color(0xFFFFF8D0)));
  }

  /// A passenger jet from above: fuselage, swept wings with engines, tailplane, cockpit windows.
  static void _drawPlane(Canvas cv, double s) {
    final c = s / 2;
    final plane = Path()
      // nose
      ..moveTo(c, s * .03)
      ..cubicTo(c + s * .05, s * .05, c + s * .055, s * .12, c + s * .055, s * .22)
      // right wing
      ..lineTo(c + s * .055, s * .36)
      ..lineTo(c + s * .46, s * .56)
      ..lineTo(c + s * .46, s * .62)
      ..lineTo(c + s * .055, s * .53)
      // body to the tail, right tailplane
      ..lineTo(c + s * .04, s * .80)
      ..lineTo(c + s * .19, s * .90)
      ..lineTo(c + s * .19, s * .95)
      ..lineTo(c + s * .015, s * .92)
      ..lineTo(c, s * .97)
      // mirror image (left side)
      ..lineTo(c - s * .015, s * .92)
      ..lineTo(c - s * .19, s * .95)
      ..lineTo(c - s * .19, s * .90)
      ..lineTo(c - s * .04, s * .80)
      ..lineTo(c - s * .055, s * .53)
      ..lineTo(c - s * .46, s * .62)
      ..lineTo(c - s * .46, s * .56)
      ..lineTo(c - s * .055, s * .36)
      ..lineTo(c - s * .055, s * .22)
      ..cubicTo(c - s * .055, s * .12, c - s * .05, s * .05, c, s * .03)
      ..close();
    _shadow(cv, plane);
    cv.drawPath(
        plane,
        Paint()
          ..color = const Color(0xFF0D47A1)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeJoin = StrokeJoin.round);
    cv.drawPath(plane, _shade(Rect.fromLTRB(c - s * .46, 0, c + s * .46, s), const [Color(0xFFCFD8DC), Colors.white, Color(0xFFCFD8DC)]));
    // engines under the wings
    final eng = _fill(const Color(0xFF546E7A));
    for (final x in [c - s * .22, c + s * .22]) {
      cv.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, s * .47), width: s * .06, height: s * .12),
          const Radius.circular(4)), eng);
    }
    // blue tail and a blue line along the body
    cv.drawPath(
        Path()
          ..moveTo(c - s * .02, s * .78)
          ..lineTo(c + s * .02, s * .78)
          ..lineTo(c + s * .012, s * .95)
          ..lineTo(c - s * .012, s * .95)
          ..close(),
        _fill(const Color(0xFF1565C0)));
    cv.drawLine(Offset(c, s * .20), Offset(c, s * .78),
        Paint()
          ..color = const Color(0x551565C0)
          ..strokeWidth = 2);
    // cockpit windows
    cv.drawPath(
        Path()
          ..moveTo(c - s * .035, s * .12)
          ..quadraticBezierTo(c, s * .085, c + s * .035, s * .12)
          ..lineTo(c + s * .03, s * .14)
          ..quadraticBezierTo(c, s * .12, c - s * .03, s * .14)
          ..close(),
        _fill(const Color(0xFF263238)));
  }

  /// A bus from above: long roof with AC units, windscreen at the front.
  static void _drawBus(Canvas cv, double s) {
    final r = Rect.fromLTRB(s * .32, s * .05, s * .68, s * .95);
    final body = Path()..addRRect(RRect.fromRectAndRadius(r, Radius.circular(s * .06)));
    _shadow(cv, body);
    _outline(cv, body);
    cv.drawPath(body, _shade(r, const [Color(0xFF0D47A1), Color(0xFF2F80ED), Color(0xFF0D47A1)]));
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(s * .35, s * .07, s * .65, s * .15), const Radius.circular(4)),
        _fill(const Color(0xFF263238)));
    final roof = Rect.fromLTRB(s * .36, s * .18, s * .64, s * .92);
    cv.drawRRect(RRect.fromRectAndRadius(roof, const Radius.circular(4)),
        _shade(roof, const [Color(0xFFB0BEC5), Color(0xFFECEFF1), Color(0xFFB0BEC5)]));
    final ac = _fill(const Color(0xFF90A4AE));
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(s * .41, s * .30, s * .59, s * .42), const Radius.circular(3)), ac);
    cv.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(s * .41, s * .62, s * .59, s * .74), const Radius.circular(3)), ac);
    final head = _fill(const Color(0xFFFFF8D0));
    cv.drawCircle(Offset(s * .37, s * .06), s * .015, head);
    cv.drawCircle(Offset(s * .63, s * .06), s * .015, head);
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
  // ---- lines drawn with only the points visible at this zoom (Douglas–Peucker), worked out once per zoom level ----
  int _simpZ = -1; // the zoom level (whole number) the lines were simplified for
  double _simpTol = 0; // metres a dropped point may be off the line (half a pixel at the next zoom level)
  final _simpCache = Expando<Map<int, List<LL>>>();

  List<LL> _simp(List<LL> pts) {
    if (pts.length < 50 || _simpTol <= 0) return pts;
    final m = _simpCache[pts] ??= {};
    if (m.length > 4) m.clear();
    return m[_simpZ] ??= simplifyLine(pts, _simpTol);
  }

  Map<String, dynamic> _line(List<LL> pts, String c, double w, double op,
          {bool dash = false, bool cas = false, int z = 0, String kind = '', int k = -1, String? cc}) =>
      {
        'type': 'Feature',
        'geometry': {
          'type': 'LineString',
          'coordinates': _simp(pts).map((p) => [p.o, p.a]).toList()
        },
        'properties': {'c': c, 'w': w, 'op': op, 'dash': dash ? 1 : 0, 'cas': cas ? 1 : 0, 'z': z, 'kind': kind, 'k': k, if (cc != null) 'cc': cc}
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
    Leg? greyLeg;
    var greyTo = 0.0;
    final zoom = m.cameraPosition?.zoom ?? 5;
    _simpZ = math.min(22, math.max(0, zoom.floor()));
    _simpTol = metersPerPixel(m.cameraPosition?.target.latitude ?? 15, _simpZ + 1.0) * .5;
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
        lines.add(_line(r.pts, nav ? '#4285f4' : _rt, nav ? 6 : (al != null ? 5 : 4), dim ? .3 : (nav || al != null ? .95 : .6),
            cas: (nav || al != null) && !dim, z: 2, cc: nav ? '#1a4fa0' : null));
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
        lines.add(_line(a.trk.rr!.p.pts, nav ? '#4285f4' : _rt, nav ? 6 : 5, 1, cas: true, z: 7, cc: nav ? '#1a4fa0' : null));
      }
      // the road already driven: grey, drawn over the blue (like Google Maps)
      if (navLeg != null) {
        // up to where the vehicle is drawn now; the animator draws the rest as it moves
        final s = identical(navLeg, _path) && _pTo != null ? math.min(_s, a.trk.navS) : a.trk.navS;
        final done = _travelled(navLeg, s);
        if (done.length > 1) lines.add(_grey(done));
        greyLeg = navLeg;
        greyTo = s;
      }
      if (trip) pts.add(_pt(a.start!.ll, {'r': 8, 'c': '#ffffff', 'sc': _rt, 'sw': 4, 'z': 6}));
      final mk = '#${TG.mk.toARGB32().toRadixString(16).substring(2)}';
      for (var i = 0; i < a.order.length; i++) {
        final o = a.order[i];
        if (!a.passType(o.p) && i != a.selected) continue; // hidden by the kind filter (Temple, Waterfall…)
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
        final on = m.active && !m.quiet;
        // the road they took (also the part sent late, after a stretch without signal)
        if (m.trail.length > 1) lines.add(_line([...m.trail, m.ll], '#8e24aa', 3, on ? .55 : .4, dash: !on, z: 8));
        // no update for a while (no signal): how far they could have gone since, from their speed then
        final reach = m.reachKm;
        if (reach != null && reach > .2) {
          pts.add(_pt(m.ll, {'r': math.min(600, math.max(14, reach * 1000 / metersPerPixel(m.lat, zoom))), 'c': '#8e24aa', 'op': .07, 'sop': .35, 'sc': '#8e24aa', 'sw': 1, 'z': 34}));
        }
        final mins = m.mins;
        pts.add(_pt(m.ll, {
          'r': 13,
          'c': on ? '#8e24aa' : '#9e9e9e',
          'sw': 3,
          'num': m.short.isNotEmpty ? m.short[0].toUpperCase() : '?',
          'lbl': on ? m.short : '${m.short} · ${mins < 60 ? '$mins min' : '${mins ~/ 60} h'} ago',
          'op': on ? 1 : .7,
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
        // navigating: your vehicle, pointing the way you go — glided there smoothly by the animator
        _animTo(g.a, g.o, g.h ?? _lastH, a.navIcon(), a.trk.snap ? navLeg : null, a.trk.navS);
      } else if (g.h != null) {
        // direction known (you have moved a little): arrow pointing that way
        me.add(_pt(LL(g.a, g.o), {'h': g.h, 'ic': 'nav-arrow'}));
      } else {
        pts.add(_pt(LL(g.a, g.o), {'r': 9, 'c': _rt, 'sw': 3, 'z': 41}));
      }
    }
    // Only send what changed: typing in the search box (and other UI updates) notifies the app on every
    // key press, and re-sending unchanged lines / markers made the map flicker.
    if (!nav && _pTo != null) _stopAnim();
    final src = {'xroads': _crossings(), 'lines': lines, 'pts': pts, 'bub': bub, 'cone': cone, if (!nav || _pTo == null) 'me': me};
    for (final e in src.entries) {
      final fc = {'type': 'FeatureCollection', 'features': e.value};
      final sig = deepHash(fc); // a number per source, not the whole GeoJSON text kept in memory
      if (_sent[e.key] == sig) continue;
      try {
        await m.setGeoJsonSource(e.key, fc);
        _sent[e.key] = sig;
      } catch (_) {}
      if (e.key == 'lines') {
        _greyLeg = greyLeg;
        _greyTo = greyTo;
      }
    }
  }

  /// The learned road crossings: a piece of road from one side to the other, its outline only in the gap between.
  List<Map<String, dynamic>> _crossings() {
    final dark = MapStyle.darkBase(TG.light) && MapStyle.lyr() == 'map';
    LL mid(LL a, LL b, double f) => LL(a.a + (b.a - a.a) * f, a.o + (b.o - a.o) * f);
    return [
      for (final x in Crossings.i.list) ...[
        _line([mid(x.a, x.b, .35), mid(x.a, x.b, .65)], dark ? '#0b1424' : '#c4c0b8', 1, 1, cas: true),
        _line([x.a, x.b], dark ? '#2e4c7a' : '#ffffff', 1, 1),
      ]
    ];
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
    if (r.follow && r.center != null && app.navOn && app.trk.on) {
      // navigating: the animator moves the camera with the vehicle every frame
      final cp = m.cameraPosition;
      final now = DateTime.now().millisecondsSinceEpoch;
      _fz = r.zoom ?? _fz ?? cp?.zoom ?? 16;
      _ft = r.tilt ?? 55;
      final far = !_fol || cp == null || hav(cp.target.latitude, cp.target.longitude, r.center!.a, r.center!.o) > .3 ||
          (cp.zoom - _fz!).abs() > 2;
      if (far) {
        // coming from somewhere else (start, re-centre): one smooth flight there, then follow frame by frame
        _cz = _fz;
        _ct = _ft;
        _holdUntil = now + 750;
        m.animateCamera(
            CameraUpdate.newCameraPosition(
                CameraPosition(target: LatLng(r.center!.a, r.center!.o), zoom: _fz!, bearing: r.bearing ?? cp?.bearing ?? 0, tilt: _ft!)),
            duration: const Duration(milliseconds: 700));
      }
      _cz ??= cp?.zoom ?? _fz;
      _ct ??= cp?.tilt ?? _ft;
      _fol = true;
      if (!_tk.isActive && _pTo != null) _tk.start();
      return;
    }
    _fol = false;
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
      final pd = widget.padFn?.call();
      Log.add('map: fit ${p.length} pts, pad ${pd?.left.round() ?? 0}/${math.min(pd?.bottom ?? widget.bottomPad, h * .5).round()} of h ${h.round()}');
      m.animateCamera(CameraUpdate.newLatLngBounds(
          LatLngBounds(southwest: LatLng(a0, o0), northeast: LatLng(a1, o1)),
          left: 50 + (pd?.left ?? 0),
          top: 150,
          right: 70,
          bottom: math.min(pd?.bottom ?? widget.bottomPad, h * .5) + 30));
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
  Widget build(BuildContext context) => Stack(children: [
        Positioned.fill(child: _map()),
        // your car / bike while the map follows you
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: LayoutBuilder(builder: (_, z) => CustomPaint(painter: VehiclePainter(_pose, _youAt(z.biggest)))),
            ),
          ),
        ),
      ]);

  Widget _map() {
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
          Log.add('map: created (gen $_mapGen)');
          c?.removeListener(_camMoved);
          c = ctl;
          ctl.addListener(_camMoved);
          ready = false;
          _sent.clear();
        },
        onStyleLoadedCallback: _onStyle,
        onMapClick: _onClick,
        onMapLongClick: (pt, ll) => _dropPin(ll),
        onCameraIdle: () {
          _saveCam();
          // zoomed to another level: the lines are drawn again with the detail that level needs
          final zl = (c?.cameraPosition?.zoom ?? 5).floor();
          if (app.trk.on || app.pinPt != null || zl != _simpZ) _sync();
          // shops / buildings added in the app: shown when zoomed in to street level
          final cp = c?.cameraPosition;
          if (cp != null) {
            MapPlaces.i.around(LL(cp.target.latitude, cp.target.longitude), cp.zoom,
                inTrip: (a, o) => app.places.any((p) => hav(p.a, p.o, a, o) < .15));
          }
        },
      ),
    );
  }
}

/// Map-type options persisted like the web app.
void setLyr(String v) => Store.lsSet('lyr', v);
