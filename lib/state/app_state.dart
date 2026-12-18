import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/models.dart';
import '../core/place_types.dart';
import '../core/store.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/autocomplete.dart';
import '../services/backend.dart';
import '../services/bg_location.dart';
import '../services/day_plan.dart';
import '../services/details.dart';
import '../services/geocode.dart';
import '../services/net.dart';
import '../services/places.dart';
import '../services/friends.dart';
import '../services/group_trip.dart';
import '../services/hazards.dart';
import '../services/home_widget_svc.dart';
import '../services/local_services.dart';
import '../services/map_extras.dart';
import '../services/offline_router.dart';
import '../services/opening_hours.dart';
import '../services/reviews.dart';
import '../services/road_in.dart';
import '../services/routing.dart';
import '../services/video_sink.dart';
import '../services/voice.dart';

part 'trips.dart';
part 'nav.dart';
part 'search.dart';

/// Place in the trip order: p = place, leg = straight km from the previous one, day = day index.
class Ord {
  final Place p;
  final double leg;
  int day;
  Ord(this.p, this.leg, [this.day = 0]);
}

class Tour {
  final List<Leg> legs;
  Tour(this.legs);
}

class Dm {
  LL? src;
  bool live = false;
  Map<String, ({double km, bool road})> d = {};
  String key = '';
}

/// GPS tracking / navigation state.
class Trk {
  bool on = false, follow = true;
  StreamSubscription<Position>? sub;
  ({double a, double o, double acc, double? h})? pos, disp;
  ({Leg p, Place to, List<RStep> steps, double min})? rr;
  bool got = false;
  final Set<String> arr = {};
  bool rrBusy = false;
  int rrT = 0;
  String banner1 = '', banner2 = '';
  // full-screen navigation (Google Maps style): next turn, distance to it, what is left
  String navArrow = '', navText = '', navIn = '', navTo = '';
  bool navOff = false; // off the route, finding a new one
  double remKm = 0;
  double spd = 0; // m/s from the GPS
  int offN = 0; // GPS fixes in a row that were off the route (re-route after 2, so GPS jumps don't trigger it)
  int fastT = 0; // last "is there a faster route?" check
  double remMin = 0; // minutes left on the route being followed
  bool rotated = false; // map turned to the direction of travel
  // like Google Maps: which road to take at the next turn ('flyover' / 'service' / 'main') and its lanes
  String navHint = '', navLanes = '', navMod = '';
  // the road being followed and how far along it you are (metres) — the part behind you is drawn grey
  Leg? navLeg;
  double navS = 0;
  // speed limit of the road you are on (km/h, 0 = not known) and whether you are over it
  int limit = 0;
  bool over = false;
  int overN = 0, slowT = 0;
  // the next reported hazard ahead on the route (speed breaker, pothole, police…) and how far (metres)
  String hzType = '', hzId = '';
  double hzIn = 0;
  // the GPS keeps going in the background (navigation with the screen off)
  bool bg = false;
  // a detour while navigating (petrol pump, charger, hotel…): where you were going before it
  bool detour = false;
  Place? detourPrev;
  // the road being followed was worked out on the phone, with no signal
  bool offline = false;
}

/// A camera move the map should perform.
class CamReq {
  final LL? center;
  final double? zoom;
  final List<LL>? fit;
  /// map rotation (degrees, 0 = north up) and tilt — used while navigating, like Google Maps
  final double? bearing, tilt;

  /// Navigating: the map glides with your vehicle frame by frame (instead of one jump per GPS fix).
  final bool follow;
  CamReq({this.center, this.zoom, this.fit, this.bearing, this.tilt, this.follow = false});
}

class Pin {
  double a, o, acc;
  String n;
  bool review;
  Pin(this.a, this.o, {this.acc = 0, this.n = '', this.review = false});
}

class StopEdit {
  String q;
  Pt? p;
  final TextEditingController ctrl;
  StopEdit(this.q, this.p) : ctrl = TextEditingController(text: q);
}

typedef ToastFn = void Function(String msg, {String? btn, VoidCallback? fn, int ms});

const dayColors = [
  '#1a73e8', '#e8710a', '#188038', '#a142f4', '#d01884', '#12b5cb', '#c5221f',
  '#9334e6', '#b06000', '#5f6368', '#0b8043', '#3f51b5', '#795548', '#ad1457'
];
String dayCol(int d) => dayColors[d % dayColors.length];

/// Everything the app knows (port of the web app's global variables) + the actions.
class AppState extends AppBase with TripsM, SearchM, NavM {
  AppState() : super();
}

abstract class AppBase extends ChangeNotifier {
  AppBase() {
    q0Ctrl = TextEditingController();
    qCtrl = TextEditingController();
    AC.trips = () => tr.values;
    // the place list shows the weather per day and the ratings: draw it again when they arrive
    Weather.i.addListener(notifyListeners);
    Reviews.i.addListener(notifyListeners);
    LocalServices.i.addListener(notifyListeners);
  }

  // ---- UI hooks (set by the widgets) ----
  /// Pop-up shown before asking for any access (location, photos…). Returns true for the main button.
  Future<bool> Function(String icon, String title, String msg, String ok, String? cancel) askFn =
      (i, t, m, o, c) async => true;
  Future<bool> ask(String icon, String title, String msg, {String ok = 'Allow', String? cancel = 'Not now'}) =>
      askFn(icon, title, msg, ok, cancel);
  ToastFn toastFn = (m, {btn, fn, ms = 4000}) {};
  void toast(String m, {String? btn, VoidCallback? fn, int ms = 4000}) => toastFn(m, btn: btn, fn: fn, ms: ms);

  /// Shows "Book a gate pass" for a trip (see passCheck).
  void Function(Trip t)? passFn;
  final camReq = ValueNotifier<CamReq?>(null);
  final sheetReq = ValueNotifier<String>('peek');
  final barMinReq = ValueNotifier<bool>(false);
  String curTab = Store.ls('tab')?.toString() ?? 'map';
  bool loginShown = true;

  /// Full-screen live navigation is showing.
  bool navOn = false;

  /// Zoom of the map camera (reported by the map when it stops moving).
  double camZoom = 0;

  /// Trip Mode (on by default): places to visit, entry point, visiting order.
  /// Off = plain navigation from the start to the destination, like Google Maps.
  bool tripMode = Store.ls('tripMode') != 'off';

  Place? _dp;

  /// The destination itself as a place (the same object while it doesn't change, so navigation can compare it).
  Place? destPlace() {
    final d = dest;
    if (d == null) return null;
    if (_dp == null || _dp!.a != d.lat || _dp!.o != d.lng || _dp!.n != d.name) _dp = Place(n: d.name, a: d.lat, o: d.lng);
    return _dp;
  }

  /// Open the trip video screen after signing in (asked for it as a guest).
  bool pendVideo = false;

  void sheet(String m) {
    sheetReq.value = m;
  }

  void cam(CamReq r) => camReq.value = r;

  // ---- search bar ----
  late final TextEditingController q0Ctrl, qCtrl;
  int radius = 10000;
  List<StopEdit> stp = [];
  bool busy = false;

  // ---- map state ----
  Trip? dest;
  List<Place> places = [];
  TripRoute? route;
  Pt? gpsPos;
  int gpsT = 0; // when gpsPos was last read from the GPS
  Place? start;

  /// Where the tour line begins: the point on the road where you leave it for the first
  /// "on the way" place, or the entry point when nothing is on the way.
  Place? tourFrom;
  Place get tour0 => tourFrom ?? start!;
  List<Ord> order = [];
  int selected = -1;
  bool detailOpen = false;
  bool picking = false;
  Tour? tour;
  String tourSig = '';
  int tourSeq = 0;
  List<Seg> legs = [];
  Journey? curRes;
  Place? curTo;
  String tab = 'todo';
  LL? focusPt;
  Pin? pinPt;

  /// A name tapped on the map (shop, temple, village…): shown in a small card with a Route button.
  ({String n, String kind, LL ll})? mapPick;

  void pickOnMap(String n, String kind, LL ll) {
    mapPick = (n: n, kind: kind, ll: ll);
    focusPt = ll;
    notifyListeners();
  }

  void clearPick() {
    if (mapPick == null) return;
    mapPick = null;
    focusPt = null;
    notifyListeners();
  }
  bool sugMode = false;
  final trk = Trk();
  Map<String, Viewed> viewed = {};
  final Map<String, Det> det = {};
  int dayF = -1;

  /// Place kinds to show (Temple, Waterfall…); empty = all.
  Set<String> typeF = {};
  bool passType(Place p) => typeF.isEmpty || typeF.contains(PlaceTypes.of(p));
  void toggleType(String id) {
    if (!typeF.remove(id)) typeF.add(id);
    selected = -1;
    notifyListeners();
  }

  void clearTypes() {
    typeF = {};
    notifyListeners();
  }
  final dm = Dm();
  int dmT = 0;
  String note = '';
  String msg = 'Where to? Search a destination above, or plan a full trip in the Trip tab.';
  Map<String, String>? msgSrc;
  int msgCount = 0;
  Map<String, int> pickSel = {};

  // route panel
  bool rcOpen = false;
  String rcMode = 'car';
  final Map<String, Journey> rcTr = {};
  final Map<String, Future<Journey>> rcPend = {};
  String? rcPre;
  int bikeSel = 0;

  // loader overlay
  bool ldOn = false;
  String ldTitle = '', ldSub = '';
  Map<String, String>? ldSrc;
  String ldCount = '';
  int busyN = 0;

  void say(String t) {
    msg = t;
    msgSrc = null;
    notifyListeners();
  }

  void loader(bool on, [String? title, String? sub]) {
    ldOn = on;
    if (on) {
      if (title != null) {
        ldTitle = title;
        ldSrc = null;
        ldCount = '';
      }
      ldSub = sub ?? '';
    }
    notifyListeners();
  }

  void loaderSrc(Map<String, String> s, List<Place> l) {
    if (!ldOn) return;
    if (s['db'] == 'ok') {
      ldSub = 'Found in our database';
    } else if (s['db'] == 'no') {
      ldSub = 'No places in our database here yet';
    }
    ldSrc = Map.of(s);
    ldCount = l.isNotEmpty ? '${l.length} places found so far' : '';
    notifyListeners();
  }

  void busyOn() {
    busyN++;
    notifyListeners();
  }

  void busyOff() {
    busyN = math.max(0, busyN - 1);
    notifyListeners();
    // the road changed and all its work is done (allow a moment: the next step may start right after)
    if (busyN == 0 && rerouteMsg.isNotEmpty) {
      Future.delayed(const Duration(milliseconds: 400), () {
        if (busyN == 0 && rerouteMsg.isNotEmpty && nowMs() - _rerouteT > 600) {
          rerouteMsg = '';
          notifyListeners();
        }
      });
    }
  }

  /// Waits until all the work started for a trip is done (road distances, the road through the places, opening
  /// hours…), so the loading card in the middle stays until the trip is complete and nothing moves after it closes.
  /// [own]: how many of the running jobs belong to the caller itself. Gives up after [maxMs].
  Future<void> settle({int own = 0, int maxMs = 20000}) async {
    final t0 = nowMs();
    var calm = 0;
    while (nowMs() - t0 < maxMs) {
      await Future.delayed(const Duration(milliseconds: 100));
      // one job often starts right after another ends: done only when nothing ran for a moment
      calm = busyN <= own ? calm + 1 : 0;
      if (calm >= 4) return;
    }
  }

  /// "Rerouting…" in the middle of the map while another road to the destination, and the trip's places on it,
  /// are worked out (instead of the thin bar at the top). [rerouteMsg] is the line under the title.
  String rerouteMsg = '';
  int _rerouteT = 0;

  void _rerouting(String why) {
    rerouteMsg = why;
    final t = _rerouteT = nowMs();
    notifyListeners();
    // nothing to wait for: hide it after a short moment; never stay longer than 25 s
    Future.delayed(const Duration(milliseconds: 1200), () {
      if (_rerouteT == t && busyN == 0 && rerouteMsg.isNotEmpty) {
        rerouteMsg = '';
        notifyListeners();
      }
    });
    Future.delayed(const Duration(seconds: 25), () {
      if (_rerouteT == t && rerouteMsg.isNotEmpty) {
        rerouteMsg = '';
        notifyListeners();
      }
    });
  }

  // ================= visited =================
  bool isV(Place p) => viewed.containsKey(p.key);
  int nextIdx() {
    for (var i = 0; i < order.length; i++) {
      if (!isV(order[i].p)) return i;
    }
    return -1;
  }

  int idxOf(String k) {
    for (var i = 0; i < order.length; i++) {
      if (order[i].p.key == k) return i;
    }
    return -1;
  }

  bool inTrip(String k) => places.any((p) => p.key == k);

  void lsSet() {
    if (dest != null && tr.containsKey(dest!.id)) {
      dest!.viewed = viewed;
      saveTrip(dest!);
    }
  }

  void markViewed(Place p) {
    final k = p.key;
    viewed[k] = Viewed(p.n, nowMs(), dest?.name ?? '', p.a, p.o);
    lsSet();
    selected = -1;
    closeDetail();
    render();
    sheet('half');
    if (trk.on) navUpdate();
    toast('Marked “${p.n}” as viewed', btn: 'Undo', ms: 7000, fn: () {
      viewed.remove(k);
      lsSet();
      selected = -1;
      render();
      if (trk.on) navUpdate();
      toast('Restored “${p.n}” to your list');
    });
  }

  void unvisit(String k) {
    final v = viewed.remove(k);
    if (v == null) return;
    lsSet();
    render();
    if (trk.on) navUpdate();
    toast('“${v.n}” moved back to To visit', btn: 'Undo', ms: 7000, fn: () {
      viewed[k] = v;
      lsSet();
      render();
    });
  }

  void focusOn(double a, double o) {
    trk.follow = false;
    focusPt = LL(a, o);
    cam(CamReq(center: LL(a, o), zoom: 14.5));
    sheet('peek');
    notifyListeners();
    Timer(const Duration(seconds: 3), () {
      focusPt = null;
      notifyListeners();
    });
  }

  void setTab(String t) {
    tab = t;
    selected = -1;
    if (t == 'pick') pickInit();
    closeDetail();
    notifyListeners();
  }

  // ================= choose which places to visit =================
  List<Place> active() {
    if (dest == null || dest!.sel == null) return places;
    final a = places.where((p) => dest!.sel!.containsKey(p.key)).toList();
    return a.isNotEmpty ? a : places;
  }

  void pickInit() {
    pickSel = {for (final p in active()) p.key: 1};
  }

  void applyPick() {
    final n = pickSel.length;
    if (n == 0 || dest == null) return;
    dest!.sel = n == places.length ? null : Map.of(pickSel);
    final r = Store.get('d', dest!.name);
    if (r != null) {
      final m = asMap(r);
      m['sel'] = dest!.sel;
      Store.put('d', dest!.name, m);
    }
    if (tr.containsKey(dest!.id)) saveTrip(dest!);
    selected = -1;
    tourSig = '';
    fit();
    setTab('todo');
    render();
    final a = active().length;
    toast('Trip re-planned with $a place${a > 1 ? 's' : ''}');
  }

  // ================= distances from the entry point, or from you while tracking =================
  double dkm(Place p) {
    final x = dm.d[p.key];
    return x != null ? x.km : (start != null ? hav(start!.a, start!.o, p.a, p.o) : 0);
  }

  String distTxt(Place p) {
    final x = dm.d[p.key];
    if (x == null) return '';
    return '${x.road ? '' : '≈ '}${x.km.toStringAsFixed(1)} km ${dm.live ? 'from you' : 'from entry'}';
  }

  bool updDist({bool force = false}) {
    if (dest == null || start == null || places.isEmpty) return false;
    final live = trk.on && trk.pos != null;
    final src = live ? LL(trk.pos!.a, trk.pos!.o) : LL(start!.a, start!.o);
    final key = '${live ? 'L' : 'S'}${src.a.toStringAsFixed(5)},${src.o.toStringAsFixed(5)}|${places.length}';
    if (!force && key == dm.key) return false;
    if (live && !force && dm.live && dm.src != null && havLL(dm.src!, src) < 0.15 && nowMs() - dmT < 60000) return false;
    dm
      ..src = src
      ..live = live
      ..key = key
      ..d = {for (final p in places) p.key: (km: hav(src.a, src.o, p.a, p.o), road: false)};
    dmT = nowMs();
    if (!live && ekKey != _ekSig()) {
      ek.clear();
      ekKey = _ekSig();
    }
    final tok = key, ck = 'tb:$key', P = [...places];
    () async {
      List<dynamic>? t = live ? null : asList(Store.get('r', ck));
      if (t != null && t.isEmpty) t = null;
      if (t == null) {
        if (!Net.online) return;
        try {
          final res = await Routing.table(src, P.map((p) => p.ll).toList());
          t = res;
          if (!live) Store.put('r', ck, res);
        } catch (_) {
          return;
        }
      }
      if (dm.key != tok) return;
      var got = false;
      for (var j = 0; j < P.length && j < t.length; j++) {
        final v = asList(t[j]);
        if (v.isNotEmpty && v[0] != null) {
          dm.d[P[j].key] = (km: toD(v[0]) / 1000, road: true);
          if (!live && ekKey == _ekSig()) {
            ek[P[j].key] = toD(v[0]) / 1000;
            got = true;
          }
        }
      }
      // road distances from the entry point arrived: rank the places by them
      if (got) {
        render();
      } else {
        notifyListeners();
      }
    }();
    return true;
  }

  // ================= days: split the places over the trip dates =================
  int nDays([Trip? t]) => (t ?? dest)?.nDays ?? 1;

  String dayDate(int d) {
    final f = parseYmd(dest?.dFrom);
    if (f == null) return '';
    return wdDayMon(f.add(Duration(days: d)));
  }

  static int dwell(Place p) {
    final t = '${p.t} ${p.n}'.toLowerCase();
    if (RegExp('wildlife|eco-reserve|safari|national park').hasMatch(t)) return 120;
    if (RegExp('museum|gallery|palace|fort|castle|zoo|theme park|aquarium|archaeolog').hasMatch(t)) return 90;
    if (RegExp('tribal village|culture').hasMatch(t)) return 60;
    if (RegExp('garden|botanical|park|lake|boat|beach|falls|waterfall|dam').hasMatch(t)) return 60;
    if (RegExp('view|peak|point|monument|memorial').hasMatch(t)) return 30;
    if (RegExp('temple|church|mosque|worship|shrine|religious').hasMatch(t)) return 40;
    return 45;
  }

  static List<Ord> nnOrder(List<Place> list, Place from) {
    final left = [...list];
    var cur = from;
    final res = <Ord>[];
    while (left.isNotEmpty) {
      var bi = 0;
      var bd = 1e9;
      for (var i = 0; i < left.length; i++) {
        final d = hav(cur.a, cur.o, left[i].a, left[i].o);
        if (d < bd) {
          bd = d;
          bi = i;
        }
      }
      final p = left.removeAt(bi);
      res.add(Ord(p, bd));
      cur = p;
    }
    return res;
  }

  /// split a route into k consecutive days so the busiest day is as light as possible
  static List<int> partition(List<double> cost, int k) {
    final n = cost.length;
    final day = List<int>.filled(n, 0);
    if (k >= n) {
      for (var i = 0; i < n; i++) {
        day[i] = i;
      }
      return day;
    }
    final pre = <double>[0];
    for (final c in cost) {
      pre.add(pre.last + c);
    }
    final m = List.generate(n + 1, (_) => List<double>.filled(k + 1, 0));
    final dd = List.generate(n + 1, (_) => List<int>.filled(k + 1, 0));
    for (var i = 1; i <= n; i++) {
      m[i][1] = pre[i];
    }
    for (var j = 2; j <= k; j++) {
      m[1][j] = pre[1];
    }
    for (var i = 2; i <= n; i++) {
      for (var j = 2; j <= k; j++) {
        var best = double.infinity;
        var bx = 1;
        for (var x = 1; x < i; x++) {
          final v = math.max(m[x][j - 1], pre[i] - pre[x]);
          if (v < best) {
            best = v;
            bx = x;
          }
        }
        m[i][j] = best;
        dd[i][j] = bx;
      }
    }
    var i = n, j = k;
    while (j > 0 && i > 0) {
      final x = (j == 1 || i == 1) ? 0 : dd[i][j];
      for (var q = x; q < i; q++) {
        day[q] = j - 1;
      }
      i = x;
      j--;
    }
    return day;
  }

  /// Distances from the entry point used to rank the places after you arrive
  /// (road km when known, else straight-line). Filled by [updDist]; [ekKey] says which entry point.
  final Map<String, double> ek = {};
  String ekKey = '';

  String _ekSig() => start == null ? '' : '${start!.a.toStringAsFixed(5)},${start!.o.toStringAsFixed(5)}';

  double entryKm(Place p) {
    if (ekKey == _ekSig()) {
      final v = ek[p.key];
      if (v != null) return v;
    }
    return start == null ? 0 : hav(start!.a, start!.o, p.a, p.o);
  }

  /// Where you arrive at the destination: the first point of the chosen road that comes within 4 km of it.
  /// Each road comes in from its own side, so every route has its own entry point.
  Place entryFor(Trip d, RouteAlt? r) {
    final f = d.from;
    if (f != null && hav(f.lat, f.lng, d.lat, d.lng) <= math.max(4, radius / 1000)) {
      return Place(n: f.name, a: f.lat, o: f.lng);
    }
    if (r != null && r.pts.isNotEmpty) {
      var pt = r.pts.last;
      for (final q in r.pts) {
        if (hav(q.a, q.o, d.lat, d.lng) <= 4) {
          pt = q;
          break;
        }
      }
      return Place(n: 'Entering ${d.name}', a: pt.a, o: pt.o);
    }
    return Place(n: 'Start (${d.name})', a: d.lat, o: d.lng);
  }

  /// The road to the destination changed (another route picked, refreshed, new stops):
  /// move the entry point to where this road arrives and rank the places again from there.
  void routeChanged() {
    final d = dest;
    if (d == null) return;
    if (start == null || start!.n != 'Chosen point') start = entryFor(d, route);
    ek.clear();
    ekKey = '';
    dm.key = '';
    selected = -1;
    render();
  }

  // ---------------- road distances between the places ----------------
  /// Road km between every pair of points (entry point + the places), keyed "a,o>a,o". Filled by [_fetchMatrix].
  final Map<String, double> rk = {};
  String rkKey = '';
  int _rkFailT = 0;
  final Map<String, List<int>> _planCache = {};

  RoadIn? _road;
  RouteAlt? _roadOf;
  String _roadPl = '';

  /// The chosen road and where you can leave it for the trip's places (worked out once per road and set of places).
  RoadIn? _roadIn() {
    final r = route;
    if (r == null || r.pts.length < 2) return null;
    final a = active();
    final pl = a.map(_ck).join(';');
    if (!identical(r, _roadOf) || pl != _roadPl) {
      _roadOf = r;
      _roadPl = pl;
      // (the road distance table takes up to 90 points; with more places than that, straight lines are used anyway)
      _road = RoadIn.of(r.pts, r.km, a.map((p) => p.ll).toList(), max: a.length > 86 ? 14 : math.min(14, 88 - a.length));
    }
    return _road;
  }

  static Place _gate(LL q) => Place(n: '', a: q.a, o: q.o);

  static String _ck(Place p) => '${p.a.toStringAsFixed(5)},${p.o.toStringAsFixed(5)}';

  /// Road km from [a] to [b]: the road distance when known, else the straight line × 1.4 (roads wind, more so in hills).
  double roadKm(Place a, Place b) {
    if (a.a == b.a && a.o == b.o) return 0;
    final v = rk['${_ck(a)}>${_ck(b)}'];
    if (v != null) return v;
    if (start != null && a.a == start!.a && a.o == start!.o) {
      final e = ekKey == _ekSig() ? ek[b.key] : null;
      if (e != null) return e;
    }
    return hav(a.a, a.o, b.a, b.o) * 1.4;
  }

  static String _fnv(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16);
  }

  /// Fetch (or load the saved) road distances between the entry point and all the trip's places, once per set.
  void _fetchMatrix() {
    final st = start;
    if (st == null || dest == null) return;
    final org = _origin();
    // coming from home: the points where you can leave the chosen road (without a road: home itself)
    final road = org == null ? null : _roadIn();
    final P = [
      st,
      ...active(),
      if (road != null)
        for (final g in road.gates) _gate(g.$1)
      else if (org != null)
        org
    ];
    if (P.length < 3 || P.length > 90) return;
    final key = P.map(_ck).join(';');
    if (key == rkKey) return;
    if (nowMs() - _rkFailT < 60000) return; // the last try failed a moment ago
    rkKey = key;
    rk.clear();
    final ck = 'mx:${P.length}:${_fnv(key)}';
    // counted as work: the places are ordered again when it arrives (the loading card waits for it)
    busyOn();
    () async {
      var m = asList(Store.get('r', ck));
      if (m.isEmpty) {
        if (!Net.online) {
          rkKey = ''; // try again when back online
          return;
        }
        try {
          final res = await Routing.matrix(P.map((p) => p.ll).toList());
          m = res;
          Store.put('r', ck, res);
        } catch (_) {
          if (rkKey == key) rkKey = '';
          _rkFailT = nowMs();
          return;
        }
      }
      if (rkKey != key) return;
      for (var i = 0; i < P.length && i < m.length; i++) {
        final row = asList(m[i]);
        for (var j = 0; j < P.length && j < row.length; j++) {
          if (i != j && row[j] != null) rk['${_ck(P[i])}>${_ck(P[j])}'] = toD(row[j]);
        }
      }
      render(); // plan the order again with real road distances
    }()
        .whenComplete(busyOff);
  }

  /// Visiting order from [prev] (the entry point, or the last place before): the order with the least total
  /// road distance, ending wherever is best. This finishes one side before crossing to the other, never makes a
  /// U-turn for a single place, and leaves the places that are far out for the end — less driving and fuel.
  /// With [road], [prev] is your home and the way to each place is measured along the road you chose: the places
  /// you reach first on it come first, so another road (from the other side) gives another order.
  /// leg = straight km from the previous place.
  List<Ord> rankFromEntry(List<Place> list, Place prev, {RoadIn? road}) {
    final n = list.length;
    if (n == 0) return [];
    final nodes = [prev, ...list];
    // the plan only changes when the places, the start, the chosen road or the known road distances change
    final sig = '${road?.sig ?? ''}|$rkKey|${nodes.map(_ck).join(';')}|${rk.length}|${ekKey == _ekSig() ? ek.length : 0}';
    var seq = _planCache[sig];
    if (seq == null || seq.length != n) {
      final D = [
        for (var i = 0; i <= n; i++) [for (var j = 0; j <= n; j++) i == j ? 0.0 : roadKm(nodes[i], nodes[j])]
      ];
      if (road != null) {
        for (var j = 1; j <= n; j++) {
          D[0][j] = road.kmTo(nodes[j].ll, (g, _) => roadKm(_gate(g), nodes[j]));
        }
      }
      seq = n <= 13 ? _exactPath(D) : _bestPath(D);
      if (_planCache.length > 12) _planCache.clear();
      _planCache[sig] = seq;
    }
    final res = <Ord>[];
    var cur = prev;
    for (final k in seq) {
      final p = nodes[k];
      res.add(Ord(p, hav(cur.a, cur.o, p.a, p.o)));
      cur = p;
    }
    return res;
  }

  static double _pathCost(List<List<double>> D, List<int> seq) {
    var c = 0.0, cur = 0;
    for (final k in seq) {
      c += D[cur][k];
      cur = k;
    }
    return c;
  }

  /// Shortest open path from node 0 through all others (exact, Held–Karp). For up to 13 places.
  static List<int> _exactPath(List<List<double>> D) {
    final n = D.length - 1;
    final full = (1 << n) - 1;
    final dp = List<double>.filled((full + 1) * n, double.infinity);
    final par = List<int>.filled((full + 1) * n, -1);
    for (var j = 0; j < n; j++) {
      dp[(1 << j) * n + j] = D[0][j + 1];
    }
    for (var m = 1; m <= full; m++) {
      for (var j = 0; j < n; j++) {
        if ((m & (1 << j)) == 0) continue;
        final cur = dp[m * n + j];
        if (cur == double.infinity) continue;
        for (var k = 0; k < n; k++) {
          if ((m & (1 << k)) != 0) continue;
          final nm = m | (1 << k);
          final v = cur + D[j + 1][k + 1];
          if (v < dp[nm * n + k] - 1e-9) {
            dp[nm * n + k] = v;
            par[nm * n + k] = j;
          }
        }
      }
    }
    var bj = 0;
    for (var j = 1; j < n; j++) {
      if (dp[full * n + j] < dp[full * n + bj]) bj = j;
    }
    final out = <int>[];
    var m = full, j = bj;
    while (j >= 0) {
      out.add(j + 1);
      final pj = par[m * n + j];
      m &= ~(1 << j);
      j = pj;
    }
    return out.reversed.toList();
  }

  /// Short open path for many places: nearest-neighbour start, then improved with 2-opt and Or-opt moves.
  static List<int> _bestPath(List<List<double>> D) {
    final n = D.length - 1;
    final left = [for (var i = 1; i <= n; i++) i];
    var seq = <int>[];
    var cur = 0;
    while (left.isNotEmpty) {
      left.sort((x, y) => D[cur][x].compareTo(D[cur][y]));
      cur = left.removeAt(0);
      seq.add(cur);
    }
    var best = _pathCost(D, seq);
    var better = true, guard = 0;
    while (better && guard++ < 20) {
      better = false;
      // 2-opt: reverse a stretch
      for (var i = 0; i < n - 1; i++) {
        for (var k = i + 1; k < n; k++) {
          final t = [...seq.sublist(0, i), ...seq.sublist(i, k + 1).reversed, ...seq.sublist(k + 1)];
          final c = _pathCost(D, t);
          if (c < best - 1e-6) {
            seq = t;
            best = c;
            better = true;
          }
        }
      }
      // Or-opt: move a run of 1–3 places elsewhere
      for (var len = 1; len <= 3; len++) {
        for (var i = 0; i + len <= n; i++) {
          final run = seq.sublist(i, i + len);
          final rest = [...seq.sublist(0, i), ...seq.sublist(i + len)];
          for (var at = 0; at <= rest.length; at++) {
            if (at == i) continue;
            final t = [...rest.sublist(0, at), ...run, ...rest.sublist(at)];
            final c = _pathCost(D, t);
            if (c < best - 1e-6) {
              seq = t;
              best = c;
              better = true;
              break;
            }
          }
        }
      }
    }
    return seq;
  }

  /// Places that lie along the road to the destination (before you reach the entry point),
  /// in the order you pass them. Everything else is visited from the entry point afterwards.
  ({List<Ord> way, List<Place> rest, LL? leave}) onTheWay(List<Place> a) {
    final r = route, d = dest, st = start;
    if (r == null || d == null || d.from == null || st == null || r.pts.length < 2 || a.isEmpty) {
      return (way: <Ord>[], rest: a, leave: null);
    }
    final pts = r.pts;
    // where the route reaches the entry point (the start marker)
    var ei = pts.length - 1;
    var be = 1e9;
    for (var i = 0; i < pts.length; i++) {
      final x = hav(pts[i].a, pts[i].o, st.a, st.o);
      if (x < be) {
        be = x;
        ei = i;
      }
    }
    if (ei < 1) return (way: <Ord>[], rest: a, leave: null);
    final cum = List<double>.filled(ei + 1, 0);
    for (var i = 1; i <= ei; i++) {
      cum[i] = cum[i - 1] + hav(pts[i - 1].a, pts[i - 1].o, pts[i].a, pts[i].o);
    }
    const near = 2.5; // km off the road still counts as "on the way"
    final hit = <({Place p, double at, LL on})>[];
    final rest = <Place>[];
    for (final p in a) {
      // closest point on the road (on the segments, not just the corners) before the entry point
      final k = math.cos(p.a * math.pi / 180) * 111.32;
      const kk = 110.54;
      var bd = 1e9, bat = 0.0;
      LL bon = pts.first;
      for (var j = 0; j < ei; j++) {
        final aa = pts[j], bb = pts[j + 1];
        final ax = (aa.o - p.o) * k, ay = (aa.a - p.a) * kk, dx = (bb.o - aa.o) * k, dy = (bb.a - aa.a) * kk;
        final l2 = dx * dx + dy * dy;
        final t = l2 > 0 ? (-(ax * dx + ay * dy) / l2).clamp(0.0, 1.0).toDouble() : 0.0;
        final px = ax + t * dx, py = ay + t * dy;
        final dd = math.sqrt(px * px + py * py);
        if (dd < bd) {
          bd = dd;
          bat = cum[j] + t * (cum[j + 1] - cum[j]);
          bon = LL(aa.a + t * (bb.a - aa.a), aa.o + t * (bb.o - aa.o));
        }
      }
      // on the road before the entry point (and not just at the entry point itself)
      if (bd <= near && cum[ei] - bat > 1.0 && hav(p.a, p.o, st.a, st.o) > 1.0) {
        hit.add((p: p, at: bat, on: bon));
      } else {
        rest.add(p);
      }
    }
    if (hit.isEmpty) return (way: <Ord>[], rest: a, leave: null);
    hit.sort((x, y) => x.at.compareTo(y.at));
    final leave = hit.first.on;
    final way = <Ord>[];
    var prev = Place(n: 'On the way', a: leave.a, o: leave.o);
    for (final h in hit) {
      way.add(Ord(h.p, hav(prev.a, prev.o, h.p.a, h.p.o)));
      prev = h.p;
    }
    return (way: way, rest: rest, leave: leave);
  }

  /// Visiting order:
  ///  1) the places on the road to the destination, in the order you pass them;
  ///  2) once you reach the entry point, the rest in the order with the least road distance (see [rankFromEntry]).
  void compute() {
    tourFrom = null;
    if (start == null || !tripMode) {
      order = []; // Trip Mode off: no places, just the road to the destination
      return;
    }
    final a = active(), nd = nDays();
    final org = _origin();
    if (org != null && a.isNotEmpty) {
      _computeFrom(org, a, nd);
      return;
    }
    final ow = onTheWay(a);
    if (ow.leave != null) tourFrom = Place(n: 'On the way', a: ow.leave!.a, o: ow.leave!.o);
    final lastWay = ow.way.isNotEmpty ? ow.way.last.p : start!;
    final res = [...ow.way, ..._todOrder(rankFromEntry(ow.rest, lastWay), lastWay)];
    if (nd < 2) {
      for (final o in res) {
        o.day = 0;
      }
      order = res;
      return;
    }
    final auto = partition(res.map((o) => dwell(o.p) + o.leg * 1.4 / 30 * 60).toList(), nd);
    final man = dest!.days;
    final wayKeys = {for (final o in ow.way) o.p.key};
    final g = List.generate(nd, (_) => <Place>[]);
    for (var i = 0; i < res.length; i++) {
      final m = man[res[i].p.key];
      // on-the-way places belong to day 1 unless you moved them yourself
      g[(m != null && m < nd) ? m : (wayKeys.contains(res[i].p.key) ? 0 : auto[i])].add(res[i].p);
    }
    // a place closed on its day ("Closed on Mondays") moves to the nearest day it is open — unless you put it there
    final f0 = parseYmd(dest!.dFrom);
    if (f0 != null) {
      for (var d = 0; d < nd; d++) {
        for (final p in [...g[d]]) {
          if (man[p.key] != null || wayKeys.contains(p.key)) continue;
          final h = OpeningHours.i.of(p);
          if (h == null || !h.closedOn(f0.add(Duration(days: d)))) continue;
          for (var k = 1; k < nd; k++) {
            final c = [d - k, d + k].where((x) => x >= 0 && x < nd && !h.closedOn(f0.add(Duration(days: x)))).toList();
            if (c.isNotEmpty) {
              g[d].remove(p);
              g[c.first].add(p);
              break;
            }
          }
        }
      }
    }
    final out = <Ord>[];
    Place cur = start!;
    for (var d = 0; d < nd; d++) {
      final way = d == 0 ? ow.way.where((o) => g[0].contains(o.p)).toList() : <Ord>[];
      for (final o in way) {
        o.day = 0;
        out.add(o);
        cur = o.p;
      }
      final r = _todOrder(rankFromEntry(g[d].where((p) => !way.any((o) => o.p == p)).toList(), cur), cur);
      for (final o in r) {
        o.day = d;
        out.add(o);
      }
      if (r.isNotEmpty) cur = r.last.p;
    }
    order = out;
  }

  /// Where you really set off from (your home / "My location" when you planned), when it is far from the
  /// destination (over 3 km). Null when you plan from the destination itself.
  Place? _origin() {
    final f = dest?.from, st = start;
    if (f == null || st == null || !isFin(f.lat) || !isFin(f.lng)) return null;
    if (hav(f.lat, f.lng, st.a, st.o) < 3) return null;
    return Place(n: 'Start', a: f.lat, o: f.lng);
  }

  /// Where the road to the destination passes closest to [p], when that is well before the destination's entry
  /// point (more than 1 km before it): the point where you would leave the road for [p]. Null otherwise.
  LL? _leaveFor(Place p) {
    final r = route, st = start;
    if (r == null || st == null || r.pts.length < 2) return null;
    final pts = r.pts;
    var ei = pts.length - 1, be = 1e9;
    for (var i = 0; i < pts.length; i++) {
      final x = hav(pts[i].a, pts[i].o, st.a, st.o);
      if (x < be) {
        be = x;
        ei = i;
      }
    }
    if (ei < 1) return null;
    final k = math.cos(p.a * math.pi / 180) * 111.32;
    const kk = 110.54;
    var bd = 1e9, bat = 0.0, run = 0.0, total = 0.0;
    LL bon = pts.first;
    for (var j = 0; j < ei; j++) {
      final aa = pts[j], bb = pts[j + 1];
      final seg = hav(aa.a, aa.o, bb.a, bb.o);
      final ax = (aa.o - p.o) * k, ay = (aa.a - p.a) * kk, dx = (bb.o - aa.o) * k, dy = (bb.a - aa.a) * kk;
      final l2 = dx * dx + dy * dy;
      final t = l2 > 0 ? (-(ax * dx + ay * dy) / l2).clamp(0.0, 1.0).toDouble() : 0.0;
      final px = ax + t * dx, py = ay + t * dy;
      final dd = math.sqrt(px * px + py * py);
      if (dd < bd) {
        bd = dd;
        bat = run + t * seg;
        bon = LL(aa.a + t * (bb.a - aa.a), aa.o + t * (bb.o - aa.o));
      }
      run += seg;
    }
    total = run;
    // closer to that road than to the destination, and well before the entry point
    if (total - bat <= 1.0 || bd >= hav(p.a, p.o, st.a, st.o)) return null;
    return bon;
  }

  /// Visiting order when you come from far away (home → hill station): the shortest way along the road you chose
  /// and through all the places — so the places you pass on the way (or near it) come first, in the order you
  /// reach them, and the ones around the destination after. Choosing another road orders them again.
  void _computeFrom(Place org, List<Place> a, int nd) {
    final road = _roadIn();
    var res = _todOrder(rankFromEntry(a, org, road: road), org);
    // on-the-way places at the start of the order: day 1, and the tour line leaves the road for the first one
    final wayKeys = <String>{};
    LL? leave;
    for (final o in res) {
      final l = _leaveFor(o.p);
      if (l == null) break;
      leave ??= l;
      wayKeys.add(o.p.key);
    }
    if (leave != null) tourFrom = Place(n: 'On the way', a: leave.a, o: leave.o);
    // legs are measured from where the tour line starts (not from home)
    Ord again(Ord o, Place from, int day) => Ord(o.p, hav(from.a, from.o, o.p.a, o.p.o), day);
    if (nd < 2) {
      final out = <Ord>[];
      Place cur = tour0;
      for (final o in res) {
        out.add(again(o, cur, 0));
        cur = o.p;
      }
      order = out;
      return;
    }
    res = [for (var i = 0; i < res.length; i++) again(res[i], i == 0 ? tour0 : res[i - 1].p, 0)];
    final auto = partition(res.map((o) => dwell(o.p) + o.leg * 1.4 / 30 * 60).toList(), nd);
    final man = dest!.days;
    final g = List.generate(nd, (_) => <Place>[]);
    for (var i = 0; i < res.length; i++) {
      final m = man[res[i].p.key];
      g[(m != null && m < nd) ? m : (wayKeys.contains(res[i].p.key) ? 0 : auto[i])].add(res[i].p);
    }
    final f0 = parseYmd(dest!.dFrom);
    if (f0 != null) {
      for (var d = 0; d < nd; d++) {
        for (final p in [...g[d]]) {
          if (man[p.key] != null || wayKeys.contains(p.key)) continue;
          final h = OpeningHours.i.of(p);
          if (h == null || !h.closedOn(f0.add(Duration(days: d)))) continue;
          for (var k = 1; k < nd; k++) {
            final c = [d - k, d + k].where((x) => x >= 0 && x < nd && !h.closedOn(f0.add(Duration(days: x)))).toList();
            if (c.isNotEmpty) {
              g[d].remove(p);
              g[c.first].add(p);
              break;
            }
          }
        }
      }
    }
    final out = <Ord>[];
    Place cur = org;
    for (var d = 0; d < nd; d++) {
      // until the first place you are still on the road from home
      final r = _todOrder(rankFromEntry(g[d], cur, road: identical(cur, org) ? road : null), cur);
      for (var i = 0; i < r.length; i++) {
        out.add(again(r[i], d == 0 && i == 0 ? tour0 : (i == 0 ? cur : r[i - 1].p), d));
      }
      if (r.isNotEmpty) cur = r.last.p;
    }
    order = out;
  }

  /// Places best seen early (sunrise, morning only) first in the day, sunset / night ones last.
  /// The straight-line legs are measured again from [from] in the new order.
  static List<Ord> _todOrder(List<Ord> r, Place from) {
    if (r.length < 2 || r.every((o) => DayPlan.todRank(o.p) == 1)) return r;
    final s = [
      for (var k = 0; k <= 2; k++) ...r.where((o) => DayPlan.todRank(o.p) == k),
    ];
    final out = <Ord>[];
    var cur = from;
    for (final o in s) {
      out.add(Ord(o.p, hav(cur.a, cur.o, o.p.a, o.p.o), o.day));
      cur = o.p;
    }
    return out;
  }

  static const _wdNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  /// Time-aware day plan: when you arrive at and leave each place (drive + time there), starting each day at
  /// [DayPlan.startMin]; waits for opening time, warns about closed days, and puts sunrise / sunset spots at
  /// the right time of day. One entry per place in [order].
  List<Slot?> timePlan() {
    final out = List<Slot?>.filled(order.length, null);
    final d0 = dest;
    if (d0 == null || order.isEmpty || start == null) return out;
    final f0 = parseYmd(d0.dFrom) ?? DateTime.now();
    // the trip is on today: today's plan starts now, from where you are, without the places already visited
    final live = liveDay(), now = DateTime.now(), nowMin = now.hour * 60 + now.minute;
    var startHere = false;
    var day = -1, t = 0, first = false;
    for (var i = 0; i < order.length; i++) {
      final o = order[i];
      if (o.day == live && isV(o.p)) continue; // done already: no time for it today
      if (o.day != day) {
        day = o.day;
        t = DayPlan.startMin;
        first = true;
        if (day == live) {
          t = math.max(t, nowMin);
          startHere = trk.on && trk.pos != null;
        }
        if (day == 0 && d0.from != null && route != null && route!.pts.length > 1) {
          // the drive from home to where the tour starts
          final full = hav(d0.from!.lat, d0.from!.lng, d0.lat, d0.lng), part = hav(d0.from!.lat, d0.from!.lng, tour0.a, tour0.o);
          if (full > 3) t += (route!.min * (part / full).clamp(0.0, 1.0)).round();
        }
      }
      final l = tour != null && i < tour!.legs.length ? tour!.legs[i] : null;
      var drive = (l != null && !l.straight ? l.min : o.leg * 1.4 / 30 * 60).round();
      if (startHere) {
        // the first place left today: from where you are now (hill roads: ~30 km/h, 1.4 × straight line)
        drive = (hav(trk.pos!.a, trk.pos!.o, o.p.a, o.p.o) * 1.4 / 30 * 60).round();
        startHere = false;
      }
      final date = f0.add(Duration(days: day));
      final sun = DayPlan.sun(date, o.p.a, o.p.o);
      final rank = DayPlan.todRank(o.p);
      // a sunrise spot first thing in the day: leave early enough to be there at sunrise
      if (first && day != live && rank == 0 && sun != null && t + drive > sun.$1 + 20) t = math.max(sun.$1 - 20 - drive, 4 * 60);
      t += drive;
      var warn = '';
      var bad = false;
      if (rank == 2 && sun != null && t < sun.$2 - 60) {
        t = sun.$2 - 50; // a sunset point: be there before sunset
        warn = 'Sunset ${DayPlan.clock(sun.$2)}';
      }
      final hr = OpeningHours.i.of(o.p)?.on(date);
      if (hr != null && hr.isEmpty) {
        warn = 'Closed on ${_wdNames[date.weekday - 1]}s';
        bad = true;
      } else if (hr != null) {
        final open = hr.where((x) => t < x.$2).toList();
        if (open.isEmpty) {
          warn = 'Closes at ${Hours.hhmm(hr.last.$2)}';
          bad = true;
        } else if (t < open.first.$1) {
          if (open.first.$1 - t <= 90) t = open.first.$1; // wait for it to open
          warn = 'Opens at ${Hours.hhmm(open.first.$1)}';
        }
      }
      final arrive = t, leave = t + dwell(o.p);
      if (warn.isEmpty && sun != null) {
        if (rank == 0 && arrive > sun.$1 + 150) warn = 'Best early (sunrise ${DayPlan.clock(sun.$1)})';
        if (rank == 1 && DayPlan.outdoor(o.p) && leave > sun.$2 + 30) warn = 'After dark (sunset ${DayPlan.clock(sun.$2)})';
      }
      out[i] = Slot(arrive, leave, warn, bad);
      t = leave;
      first = false;
    }
    return out;
  }

  ({int n, int v, double min, double drive}) dayStats(int d) {
    var n = 0, v = 0;
    double mn = 0, dr = 0;
    for (var i = 0; i < order.length; i++) {
      final o = order[i];
      if (o.day != d) continue;
      n++;
      if (isV(o.p)) v++;
      final l = tour != null && i < tour!.legs.length ? tour!.legs[i] : null;
      final t = l != null && !l.straight ? l.min : o.leg * 1.4 / 30 * 60;
      dr += t;
      mn += t + dwell(o.p);
    }
    return (n: n, v: v, min: mn, drive: dr);
  }

  // ================= a realistic day: how many places fit, and what to do with the rest =================
  /// Today's trip day while the trip is on (its dates include today, or it has no dates and you are
  /// tracking); -1 otherwise.
  int liveDay() {
    final d = dest;
    if (d == null || d.done) return -1;
    final f = parseYmd(d.dFrom);
    final now = DateTime.now();
    if (f == null) return trk.on ? 0 : -1;
    final k = DateTime(now.year, now.month, now.day).difference(DateTime(f.year, f.month, f.day)).inDays;
    return k >= 0 && k < nDays() ? k : -1;
  }

  /// The day is over (an earlier day of a trip that is on, or today after the day ends).
  bool dayOver(int d) {
    final l = liveDay();
    if (l < 0) return false;
    final now = DateTime.now();
    return d < l || (d == l && now.hour * 60 + now.minute >= DayPlan.endMin);
  }

  /// Day [d]'s places not visited yet (in visiting order), and those of them that don't fit before the day
  /// ends ([DayPlan.endMin]) — from the time plan: drive + time at each place, opening hours, now / where you
  /// are for today.
  ({List<Place> left, List<Place> extra}) dayFit(int d, List<Slot?> plan) {
    final left = <Place>[], extra = <Place>[];
    for (var i = 0; i < order.length; i++) {
      final o = order[i];
      if (o.day != d || isV(o.p)) continue;
      left.add(o.p);
      final sl = i < plan.length ? plan[i] : null;
      if (sl != null && sl.leave > DayPlan.endMin + 15) extra.add(o.p);
    }
    return (left: left, extra: extra);
  }

  /// You chose "Keep all" for day [d] (asked again when places are added to or taken out of that day).
  bool keptAll(int d) => dest?.keepAll['$d'] == dayStats(d).n;

  void keepAll(List<int> ds) {
    final t = dest;
    if (t == null) return;
    for (final d in ds) {
      t.keepAll['$d'] = dayStats(d).n;
    }
    saveTrip(t);
    render();
  }

  /// Move places to day [to] (an "Undo" puts them back).
  void moveToDay(List<Place> ps, int to) {
    final t = dest;
    if (t == null || ps.isEmpty) return;
    final prev = {for (final p in ps) p.key: t.days[p.key]};
    for (final p in ps) {
      t.days[p.key] = to;
    }
    saveTrip(t);
    selected = -1;
    closeDetail();
    render();
    toast('Moved ${ps.length} place${ps.length > 1 ? 's' : ''} to Day ${to + 1}', btn: 'Undo', ms: 7000, fn: () {
      prev.forEach((k, v) {
        if (v == null) {
          t.days.remove(k);
        } else {
          t.days[k] = v;
        }
      });
      saveTrip(t);
      render();
    });
  }

  /// One more day at the end of the trip (no dates yet: today and tomorrow); [then] runs on the new day count.
  void addDay({List<Place> move = const []}) {
    final t = dest;
    if (t == null) return;
    final f = parseYmd(t.dFrom), e = parseYmd(t.dTo);
    final oF = t.dFrom, oT = t.dTo;
    if (f == null || e == null) {
      final n = DateTime.now();
      t.dFrom = ymd(n);
      t.dTo = ymd(n.add(const Duration(days: 1)));
    } else {
      t.dTo = ymd(e.add(const Duration(days: 1)));
    }
    final nd = nDays();
    for (final p in move) {
      t.days[p.key] = nd - 1;
    }
    saveTrip(t);
    tourSig = '';
    render();
    toast('Trip is now $nd days${move.isNotEmpty ? ' · ${move.length} place${move.length > 1 ? 's' : ''} on Day $nd' : ''}',
        btn: 'Undo', ms: 7000, fn: () {
      t.dFrom = oF;
      t.dTo = oT;
      for (final p in move) {
        t.days.remove(p.key);
      }
      saveTrip(t);
      tourSig = '';
      render();
    });
  }

  /// Take places out of the trip (they stay in the "Choose" list, to put back any time).
  void dropPlaces(List<Place> ps) {
    final t = dest;
    if (t == null || ps.isEmpty) return;
    final drop = {for (final p in ps) p.key};
    final keep = {for (final p in active()) if (!drop.contains(p.key)) p.key: 1};
    if (keep.isEmpty) {
      toast('Keep at least one place in the trip');
      return;
    }
    final prev = t.sel == null ? null : Map.of(t.sel!);
    _setSel(keep.length == places.length ? null : keep);
    toast('Removed ${ps.length} place${ps.length > 1 ? 's' : ''} from the trip (add back in Choose)', btn: 'Undo', ms: 8000,
        fn: () => _setSel(prev));
  }

  void _setSel(Map<String, int>? sel) {
    final t = dest;
    if (t == null) return;
    t.sel = sel;
    final r = Store.get('d', t.name);
    if (r != null) {
      final m = asMap(r);
      m['sel'] = t.sel;
      Store.put('d', t.name, m);
    }
    if (tr.containsKey(t.id)) saveTrip(t);
    selected = -1;
    tourSig = '';
    closeDetail();
    render();
  }

  void setDay(Place p, int d) {
    final k = p.key, prev = dest!.days[k];
    dest!.days[k] = d;
    saveTrip(dest!);
    selected = -1;
    closeDetail();
    render();
    toast('Moved “${p.n}” to Day ${d + 1}', btn: 'Undo', ms: 6000, fn: () {
      if (prev == null) {
        dest!.days.remove(k);
      } else {
        dest!.days[k] = prev;
      }
      saveTrip(dest!);
      render();
    });
  }

  void autoPlan() {
    final keep = Map.of(dest!.days);
    dest!.days = {};
    saveTrip(dest!);
    render();
    toast('Days planned automatically', btn: 'Undo', ms: 6000, fn: () {
      dest!.days = keep;
      saveTrip(dest!);
      render();
    });
  }

  void showDay(int d) {
    dayF = d;
    selected = -1;
    closeDetail();
    if (d < 0) {
      fit();
    } else {
      fitPts(order.where((o) => o.day == d).map((o) => o.p.ll).toList());
    }
    notifyListeners();
  }

  void fitPts(List<LL> p) {
    if (p.isEmpty) return;
    cam(CamReq(fit: p));
  }

  void fit() {
    // Trip Mode off: the road (or start + destination), like Google Maps
    if (!tripMode && dest != null) {
      if (route != null && route!.pts.length > 1) {
        fitRoute();
        return;
      }
      final d = dest!, f = d.from;
      cam(f == null ? CamReq(center: LL(d.lat, d.lng), zoom: 15) : CamReq(fit: [LL(f.lat, f.lng), LL(d.lat, d.lng)]));
      return;
    }
    final p = [...active().map((x) => x.ll), if (start != null) start!.ll];
    if (p.isEmpty) return;
    cam(CamReq(fit: p));
  }

  void fitSegs() {
    final p = [for (final g in legs) ...g.pts];
    if (p.isNotEmpty) cam(CamReq(fit: p));
  }

  void fitRoute() {
    if (route != null && route!.pts.isNotEmpty) cam(CamReq(fit: route!.pts));
  }

  List<LL> tourPts() => [tour0.ll, ...order.map((o) => o.p.ll)];

  Future<void> buildTour() async {
    final seq = ++tourSeq;
    if (start == null || order.isEmpty) {
      tour = null;
      return;
    }
    final pts = tourPts();
    busyOn();
    try {
      final l = await Routing.routeLegs('car', pts);
      if (seq != tourSeq) return;
      tour = Tour([
        for (var i = 0; i < l.length; i++)
          l[i] ?? Leg([pts[i], pts[i + 1]], havLL(pts[i], pts[i + 1]), 0, [], straight: true)
      ]);
      notifyListeners();
      if (trk.on) navUpdate();
    } catch (_) {
    } finally {
      busyOff();
    }
  }

  void render() {
    _fetchMatrix();
    compute();
    updDist();
    final sig = start != null && order.isNotEmpty
        ? tourPts().map((p) => '${p.a.toStringAsFixed(5)},${p.o.toStringAsFixed(5)}').join(';')
        : '';
    if (sig != tourSig) {
      tourSig = sig;
      tour = null;
      buildTour();
    }
    if (!navOn) _widgetIdle();
    notifyListeners();
  }

  /// The home-screen widget when not navigating: the next place of the open trip.
  void _widgetIdle() {
    final d = dest;
    if (d == null) {
      NextStopWidget.update('Tour Guide', 'Open a trip to see your next stop', force: true);
      return;
    }
    final n = nextIdx();
    if (n < 0) {
      NextStopWidget.update(d.titleText, order.isEmpty ? 'Tap to open your trip' : 'All places visited 🎉', force: true);
      return;
    }
    final left = order.where((o) => !isV(o.p)).length;
    NextStopWidget.update('Next stop: ${order[n].p.n}', '${d.titleText} · $left of ${order.length} places left', force: true);
  }

  /// Text under the search bar (same as the web app's message line).
  String listMsg() {
    if (dest == null) return msg;
    var road = 0.0, rmin = 0.0, mixed = 0.0, todo = 0, done = 0;
    var allRoad = tour != null;
    for (var i = 0; i < order.length; i++) {
      final o = order[i];
      final l = tour != null && i < tour!.legs.length ? tour!.legs[i] : null;
      if (l != null && !l.straight) {
        road += l.km;
        rmin += l.min;
        mixed += l.km;
      } else {
        allRoad = false;
        mixed += o.leg;
      }
      if (isV(o.p)) {
        done++;
      } else {
        todo++;
      }
    }
    final head = (note.isNotEmpty ? '$note ' : '') +
        (route != null && dest!.from != null
            ? '${dest!.from!.name} → ${dest!.name}: ${route!.km.toStringAsFixed(0)} km by road, about ${fmt(route!.min)}. '
            : '');
    if (order.isEmpty) return '$head${dest!.name} · no places found.';
    return '$head${dest!.name} · $todo of ${order.length} places to visit'
        '${dest!.sel != null ? ' (your selection of ${order.length} from ${places.length})' : ''}'
        '${done > 0 ? ' (grey = visited)' : ''} · distances from ${dm.live ? 'your live location' : 'the entry point'} · '
        '${tour == null ? 'finding the road route through the places…' : allRoad ? 'tour ${road.toStringAsFixed(1)} km by road (~${fmt(rmin)} driving)' : 'tour ≈ ${mixed.toStringAsFixed(1)} km (dashed legs are straight-line: road route ${Net.online ? 'unavailable' : 'not saved offline'})'}';
  }

  void closeDetail() {
    detailOpen = false;
    legs = [];
    curRes = null;
    curTo = null;
    notifyListeners();
  }

  // ================= route panel: car / train / bus / bike =================
  String trafficTxt(RouteAlt a, [String which = '']) {
    return trafficInfo(a).$2;
  }

  (String, String) trafficInfo(RouteAlt a) {
    if (a.src != 'tomtom') return ('', 'No live traffic (add TomTom)');
    if (a.delay < 1) return ('ok', 'No traffic delays');
    return (a.delay >= 15 ? 'bad' : (a.delay >= 5 ? 'mid' : 'ok'), '+${fmt(a.delay)} traffic');
  }

  void pickAlt(int k) {
    if (dest == null || route == null || route!.alts.isEmpty) return;
    final alts = [
      for (var i = 0; i < route!.alts.length; i++)
        i == route!.sel && route!.steps.isNotEmpty ? (route!.alts[i]..steps = route!.steps) : route!.alts[i]
    ];
    dest!.route = TripRoute.make(alts, k);
    route = dest!.route;
    saveTrip(dest!);
    _rerouting(route!.via.isNotEmpty ? 'Taking the road via ${route!.via} and re-planning your places on it'
        : 'Taking the new road and re-planning your places on it');
    // the entry point, the "on the way" places and the ranking all depend on which road you take
    routeChanged();
    toast('Route via ${route!.via.isNotEmpty ? route!.via : 'the selected roads'} · ${fmt(route!.min)}');
  }

  Future<void> refreshRoutes() async {
    if (dest == null || dest!.from == null) return;
    _rerouting('Checking live traffic for the best road, then re-planning your places');
    busyOn();
    try {
      final l = await Routing.altRoutes(dest!.from!, Pt(dest!.name, dest!.lat, dest!.lng), dest!.stops);
      if (l.isEmpty) return;
      final old = route?.min;
      dest!.route = TripRoute.make(l, 0);
      route = dest!.route;
      saveTrip(dest!);
      routeChanged();
      final r = route!;
      toast('Updated with live traffic — best road is ${fmt(r.min)}${r.via.isNotEmpty ? ' via ${r.via}' : ''}'
          '${old != null && (old - r.min).abs() >= 1 ? ' (${r.min < old ? '-' : '+'}${fmt((old - r.min).abs())})' : ''}');
    } catch (_) {
      toast('Could not refresh the route right now');
    } finally {
      busyOff();
    }
  }

  String mKey(String m) =>
      '$m:${dest!.from!.lat},${dest!.from!.lng}>${dest!.lat},${dest!.lng}${m == 'bike' && dest!.stops.isNotEmpty ? '|${dest!.stops.map((q) => '${q.lat},${q.lng}').join(';')}' : ''}';

  List<RouteAlt> bikeList = [];

  Future<Journey> modeFetch(String m) {
    final key = mKey(m);
    if (rcTr.containsKey(key)) return Future.value(rcTr[key]);
    if (rcPend.containsKey(key)) return rcPend[key]!;
    final o = dest!.from!, p = Pt(dest!.name, dest!.lat, dest!.lng);
    Future<Journey> pr;
    if (m == 'bike') {
      pr = Routing.altRoutes(o, p, dest!.stops, tm: 'motorcycle').then((a) {
        if (a.isEmpty) throw 'none';
        bikeList = a;
        bikeSel = 0;
        return Journey()
          ..dur = a.first.min
          ..dist = a.first.km;
      }).catchError((_) => Journey()..err = 'No motorbike route found.');
    } else {
      pr = (m == 'train' ? Transit.trainRes(o, p, Places.overpass) : Transit.busRes(o, p))
          .catchError((e) => Journey()..err = errMsg(e, 'Not available for this trip.'));
    }
    pr = pr.then((r) {
      rcTr[key] = r;
      rcPend.remove(key);
      return r;
    });
    rcPend[key] = pr;
    return pr;
  }

  String modeTime(String m) {
    if (dest == null || dest!.from == null) return '';
    if (m == 'car') return route != null ? fmt(route!.min) : '';
    final c = rcTr[mKey(m)];
    if (c == null) return '…';
    if (c.err != null) return '—';
    return fmt(c.dur);
  }

  void prefetchModes() {
    if (dest == null || dest!.from == null || route == null || !Net.online) return;
    final sig = mKey('bike');
    if (rcPre == sig) return;
    rcPre = sig;
    final d = dest;
    Timer(const Duration(milliseconds: 700), () async {
      for (final m in ['train', 'bus', 'bike']) {
        if (dest != d || !Net.online) return;
        try {
          await modeFetch(m);
        } catch (_) {}
        if (dest == d) notifyListeners();
      }
    });
  }

  void setMode(String m) {
    rcMode = m;
    if (m == 'car') legs = [];
    notifyListeners();
  }

  void showModeOnMap(String m) {
    final c = rcTr[mKey(m)];
    if (c == null) return;
    if (m == 'bike') {
      if (bikeSel < bikeList.length) legs = [Seg(bikeList[bikeSel].pts, '#6d4c41')];
    } else {
      legs = c.segs;
    }
    fitSegs();
    notifyListeners();
  }

  // ================= Google Maps links (start → stops → chosen places, by day, up to 10 stops) =================
  List<({String url, String label, String sub, int n})> gmLinks() {
    if (dest == null || order.isEmpty) return [];
    final nd = nDays();
    final mode = rcMode == 'bike' ? 'two-wheeler' : 'driving';
    final ctx = (dest!.label.isNotEmpty ? dest!.label : dest!.name)
        .split(',')
        .map((x) => x.trim())
        .where((x) => x.isNotEmpty && !RegExp(r'^\d').hasMatch(x) && !RegExp(r'^india$', caseSensitive: false).hasMatch(x))
        .take(2)
        .toList();
    String nm(String n, [List<String>? c]) {
      n = n.replaceAll(RegExp(r'\s*\(.*?\)\s*'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
      final low = n.toLowerCase();
      var cc = (c ?? ctx).where((x) => !low.contains(x.toLowerCase())).toList();
      if (n.contains(',') && cc.length > 1) cc = cc.sublist(cc.length - 1);
      return [n, ...cc].join(', ');
    }

    final g = List.generate(math.max(1, nd), (_) => <({String ll, String n})>[]);
    for (final x in order) {
      final gi = nd < 2 ? 0 : math.min(x.day, g.length - 1);
      final v = nm(x.p.n);
      if (g[gi].isNotEmpty && g[gi].last.ll == v) continue;
      g[gi].add((ll: v, n: x.p.n));
    }
    g[0] = [...dest!.stops.map((q) => (ll: nm(q.name, const []), n: q.name)), ...g[0]];
    var o = dest!.from != null
        ? (dest!.from!.name == 'My location'
            ? ''
            : nm(dest!.from!.label.isNotEmpty ? dest!.from!.label : dest!.from!.name, const []))
        : '';
    final out = <({String url, String label, String sub, int n})>[];
    for (var d = 0; d < g.length; d++) {
      final list = [...g[d]];
      final parts = (list.length / 10).ceil();
      var k = 0;
      while (list.isNotEmpty) {
        final c = list.sublist(0, math.min(10, list.length));
        list.removeRange(0, c.length);
        final t = c.last, w = c.sublist(0, c.length - 1);
        k++;
        final u = 'https://www.google.com/maps/dir/?api=1${o.isNotEmpty ? '&origin=${Uri.encodeComponent(o)}' : ''}'
            '&destination=${Uri.encodeComponent(t.ll)}${w.isNotEmpty ? '&waypoints=${Uri.encodeComponent(w.map((x) => x.ll).join('|'))}' : ''}&travelmode=$mode';
        out.add((
          url: u,
          label: '${nd > 1 ? 'Day ${d + 1} · ${dayDate(d)}' : 'Whole trip'}${parts > 1 ? ' · part $k of $parts' : ''}',
          sub: c.map((x) => x.n).join(' → '),
          n: c.length
        ));
        o = t.ll;
      }
    }
    return out;
  }

  // ================= location =================
  /// One place for every location feature (track button, "my location" in the planner, pins, start-up):
  /// checks that Location (GPS) is on, shows the system permission pop-up when needed, and tells the
  /// user what to do — with a button to open the right settings screen — when it can't continue.
  Future<bool> ensureLocation({bool quiet = false}) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (!quiet &&
            await ask('📍', 'Turn on Location',
                'Location (GPS) is turned off on your phone. Turn it on to see where you are, start trips from your location and use live navigation.',
                ok: 'Turn on')) {
          await Geolocator.openLocationSettings();
        }
        return false;
      }
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        if (quiet) return false;
        // our own pop-up first, then the system one
        if (!await ask('📍', 'Allow location access',
            'Tour Guide uses your location to show where you are, plan trips from where you start, '
            'give live navigation and record the road you travel for your trip video.')) {
          return false;
        }
        p = await Geolocator.requestPermission(); // the system pop-up
        Store.lsSet('locAsked', 1);
        Store.lsSet('locPermAsked', 1);
      }
      if (p == LocationPermission.deniedForever) {
        if (!quiet &&
            await ask('🔒', 'Location access is blocked',
                'Location is blocked for Tour Guide. Open Settings → Permissions → Location and choose “Allow while using the app”.',
                ok: 'Open settings')) {
          await Geolocator.openAppSettings();
        }
        return false;
      }
      if (p == LocationPermission.denied) {
        if (!quiet) {
          await ask('📍', 'Location not allowed',
              'Location access was not allowed, so your live location can\'t be used. Tap a location button again whenever you want to allow it.',
              ok: 'OK', cancel: null);
        }
        return false;
      }
      return true; // whileInUse or always
    } catch (e) {
      if (!quiet) toast('Location is not available on this device ($e)', ms: 6000);
      return false;
    }
  }

  Future<Pt?> getGps({bool high = true}) async {
    if (!await ensureLocation()) return null;
    try {
      final p = await Geolocator.getCurrentPosition(
          locationSettings: LocationSettings(
              accuracy: high ? LocationAccuracy.high : LocationAccuracy.medium,
              timeLimit: const Duration(seconds: 20)));
      gpsPos = Pt('My location', p.latitude, p.longitude);
      gpsT = nowMs();
      return gpsPos;
    } catch (_) {
      toast('Could not get your location. Move to an open area or try again.', ms: 6000);
      return null;
    }
  }

  bool regionDone = false;

  /// First screen: India, then your location when available.
  /// Not while the sign-in page is showing (its pop-ups would cover “Continue with Google”) —
  /// it runs once the app opens.
  /// On the first start it asks, one after the other, for location and for photos & videos (files), each with
  /// our own pop-up first and then the phone's.
  void initRegion() {
    if (loginShown) return;
    regionDone = true;
    cam(CamReq(center: const LL(22.5, 79), zoom: 3.8));
    _watchLocation();
    () async {
      // Like the web app: ask for location once on the first start (the system pop-up), quietly afterwards.
      final first = Store.ls('locAsked') == null;
      if (first) Store.lsSet('locAsked', 1);
      try {
        if (await ensureLocation(quiet: !first)) {
          await locateMe(quiet: true, startHere: true);
        } else {
          _locWanted = true; // locate automatically once Location is turned on
        }
      } catch (_) {}
      if (Store.ls('galAsked') == null) {
        _asking = true;
        try {
          await askFiles();
        } finally {
          _asking = false;
        }
      }
    }();
  }

  /// Photos & videos (files) access, asked at the first start like location: trip videos are saved in the
  /// "Tour Guide" album. Our pop-up first, then the phone's (newer Android phones need no pop-up for this).
  Future<bool> askFiles() async {
    if (kIsWeb) return true;
    if (await galleryAccess()) {
      Store.lsSet('galAsked', 1);
      return true;
    }
    final ok = await ask('🖼️', 'Allow access to photos and videos',
        'Tour Guide saves your trip videos in the album “Tour Guide” and adds photos to your trip diary. '
        'Allow access to your photos, videos and files on the next screen.',
        ok: 'Continue');
    Store.lsSet('galAsked', 1);
    if (!ok) return false;
    return galleryAccess(request: true);
  }

  // ---- your live location: found by itself as soon as Location is turned on ----
  bool _locWanted = false, _asking = false;
  StreamSubscription<ServiceStatus>? _svcSub;
  _LocLife? _life;

  void _watchLocation() {
    if (!kIsWeb && _svcSub == null) {
      try {
        _svcSub = Geolocator.getServiceStatusStream().listen((st) {
          if (st == ServiceStatus.enabled) {
            _autoLocate();
          } else {
            _locWanted = true; // turned off: find you again when it comes back
          }
        }, onError: (_) {});
      } catch (_) {}
    }
    if (_life == null) WidgetsBinding.instance.addObserver(_life = _LocLife(this));
  }

  /// Location was turned on (quick settings, or back from the Settings screen): show where you are.
  bool _autoBusy = false;
  Future<void> _autoLocate() async {
    if (!_locWanted || _autoBusy) return;
    _autoBusy = true;
    try {
      await _autoLocate2();
    } finally {
      _autoBusy = false;
    }
  }

  Future<void> _autoLocate2() async {
    // a start-up pop-up is open (photos & videos): one pop-up at a time
    for (var i = 0; _asking && i < 600; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    if (!_locWanted) return;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return; // still off: wait quietly
    } catch (_) {
      return;
    }
    // the permission pop-up still shows if it was never asked (Location was off at the first start)
    if (!await ensureLocation(quiet: Store.ls('locPermAsked') != null)) return;
    _locWanted = false;
    await locateMe(quiet: true, startHere: true);
  }

  /// Finds you and moves the map to you (the blue dot). [startHere]: also use your location as the start
  /// of the next search when the start box is empty.
  Future<bool> locateMe({bool quiet = false, bool startHere = false}) async {
    if (!await ensureLocation(quiet: quiet)) {
      _locWanted = true;
      return false;
    }
    Position? pos;
    try {
      pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 15)));
    } catch (_) {}
    if (pos == null) {
      try {
        pos = await Geolocator.getLastKnownPosition(); // not available on the web
      } catch (_) {}
    }
    if (pos == null) {
      if (!quiet) toast('Could not get your location. Move to an open area or try again.', ms: 6000);
      return false;
    }
    gpsPos = Pt('My location', pos.latitude, pos.longitude);
    gpsT = nowMs();
    if (startHere && q0Ctrl.text.trim().isEmpty) q0Ctrl.text = 'My location';
    // don't pull the map away from a trip you are looking at or from live tracking
    if (!trk.on && (dest == null || !quiet)) cam(CamReq(center: LL(pos.latitude, pos.longitude), zoom: dest == null ? 15 : 14));
    notifyListeners();
    return true;
  }

  // ================= offline-saved destinations =================
  List<Map<String, dynamic>> savedList() =>
      Store.all('d').map(asMap).where((d) => d['name'] != null).toList()
        ..sort((a, b) => toS(a['name']).compareTo(toS(b['name'])));

  Trip? findSaved(String q) {
    q = q.toLowerCase();
    if (q.isEmpty) return null;
    for (final d in Store.all('d').map(asMap)) {
      final n = toS(d['name']).toLowerCase();
      if (n == q || n.contains(q) || q.contains(n)) return Trip.fromJson(d);
    }
    return null;
  }

  void notify() => notifyListeners();

  String jsonOf(Object o) => jsonEncode(o);

  // ================= trips, account, backup =================
  Map<String, Trip> tr = {};
  String uid = 'guest';
  bool syBusy = false, syAgain = false;
  String syTxt = '';
  int syT = 0;
  String? syFid;
  Timer? syTimer;
  bool qBusy = false, supBusy = false;
  List<Map<String, dynamic>>? supMine;

  // implemented in the mixins (trips.dart, nav.dart, search.dart)
  void saveTrip(Trip t);
  Future<void> storeTrip(Trip t);
  void navUpdate();
  void stopTrk();
  void loadFeesFor(Trip d);
  void stopsFromTrip(Trip? d);
  Future<void> fetchPlacesNow();
  Future<void> reroute();
}

/// Coming back to the app (e.g. from the phone's Location settings): find you if Location was off before.
class _LocLife extends WidgetsBindingObserver {
  final AppBase app;
  _LocLife(this.app);
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) app._autoLocate();
  }
}
