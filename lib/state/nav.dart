part of 'app_state.dart';

/// Place details (photos, ways to get there) + GPS tracking & turn-by-turn.
mixin NavM on AppBase, TripsM {
  /// GPS smoothing while tracking (reset when tracking stops).
  final _gpsF = GpsKalman();

  /// No GPS fix for a few seconds = standing still: the GPS sends no new fix while you don't move (fixes come every
  /// 5 m), so the last speed (e.g. 10 km/h) stayed on screen after stopping.
  Timer? _spdT;

  /// Where you were on each road last time (metres along it): the next fix is searched near there.
  final _lastS = Expando<double>();

  /// The road followed last (kept while you are off it).
  Leg? _onLeg;

  /// A crossing was learned, or other drivers' ones arrived: the road still ahead of you may be shorter now.
  void crossingsChanged() {
    notifyListeners(); // drawn on the map
    final p = trk.navLeg, t = navTarget();
    if (!navOn || p == null || t == null) return;
    final c = cands().where((x) => identical(x.p, p) && x.to == t).toList();
    if (c.isEmpty) return;
    final n = Crossings.i.apply(p, after: trk.navS + 80);
    if (identical(n, p)) return;
    trk.rr = (p: n, to: t, steps: n.steps, min: n.min);
    toast('🛣️ Shorter way over a road crossing: ${fmt(n.min)}', ms: 5000);
    navUpdate();
  }

  // ---------- place details ----------
  int detIdx = -1;
  final Map<String, Journey> detRes = {};
  String? detChosen;
  Det? detInfo;
  int detFails = 0;

  Pt _org(int i) {
    final from = i > 0 ? order[i - 1].p : tour0;
    return dest?.from != null ? dest!.from! : Pt(from.n, from.a, from.o);
  }

  void showDetail(int i) {
    if (i < 0 || i >= order.length) return;
    final p = order[i].p;
    final from = i > 0 ? order[i - 1].p : tour0;
    final org = _org(i);
    final tl = tour != null && i < tour!.legs.length ? tour!.legs[i] : null;
    selected = i;
    detIdx = i;
    detailOpen = true;
    curTo = p;
    curRes = null;
    trk.follow = false;
    detRes.clear();
    detChosen = null;
    detInfo = null;
    detFails = 0;
    sheet('half');
    barMinReq.value = true;
    notifyListeners();
    Details.placeInfo(p, dest?.name ?? '', det).then((o) {
      if (detIdx != i || !detailOpen) return;
      detInfo = o;
      notifyListeners();
    });
    for (final m in modes.keys) {
      Future<Journey> job;
      if (m == 'train') {
        job = Transit.trainRes(org, Pt(p.n, p.a, p.o), Places.overpass);
      } else if (m == 'bus') {
        job = Transit.busRes(org, Pt(p.n, p.a, p.o));
      } else {
        final Future<Leg> lf = (m == 'car' && tl != null && !tl.straight) ? Future.value(tl) : roads.leg(from.ll, p.ll, m);
        job = lf.then((l) => Transit.mk(l, from.ll, p.ll, modes[m]![2]));
      }
      job.then((r) {
        if (detIdx != i || !detailOpen) return;
        detRes[m] = r;
        if (detChosen == null || (m == 'car' && detChosen != 'car' && !Net.online)) pickMode(m);
        notifyListeners();
      }).catchError((e) {
        if (detIdx != i || !detailOpen) return;
        detRes[m] = Journey()..err = errMsg(e, '${modes[m]![1]} directions are not available for this place.');
        detFails++;
        notifyListeners();
      });
    }
  }

  void pickMode(String m) {
    final r = detRes[m];
    if (r == null) return;
    detChosen = m;
    if (r.err != null) {
      notifyListeners();
      return;
    }
    final tr = m == 'train' || m == 'bus';
    curRes = tr ? null : r;
    legs = r.segs;
    fitSegs();
    notifyListeners();
  }

  void backFromDetail() {
    selected = -1;
    detIdx = -1;
    closeDetail();
    render();
  }

  /// Full-screen live navigation to the next place (or the place open in the details).
  Future<void> startNavigation() async {
    if (dest?.done ?? false) {
      toast('This trip is completed. Reopen it (trip bar → Reopen) to navigate again.');
      return;
    }
    if (!trk.on) {
      await startTrk(nav: true);
      if (!trk.on) return; // location not allowed / off — startTrk already said why
    } else if (!trk.bg && BgLocation.enabled) {
      _listen(true); // tracking was on already: keep it going in the background now that you navigate
    }
    trk.follow = true;
    navOn = true;
    Voice.i.reset();
    Hazards.i.show(true);
    final tg = navTarget();
    if (tg != null) Voice.i.sayK('start', p: tg.n);
    _prepOffline();
    barMinReq.value = true;
    final d = trk.disp ?? trk.pos;
    if (d != null) cam(CamReq(center: LL(d.a, d.o), zoom: navZoom(), tilt: 55, bearing: d.h, follow: true));
    notifyListeners();
  }

  /// ✕ on the navigation screen: back to the map as it was (same trip, places and selection).
  void exitNavigation() {
    navOn = false;
    if (trk.detour) {
      curTo = trk.detourPrev;
      trk.detour = false;
      trk.detourPrev = null;
    }
    stopTrk();
    if (detailOpen && legs.isNotEmpty) {
      fitSegs();
    } else {
      fit();
    }
    sheet(detailOpen ? 'half' : 'peek');
    notifyListeners();
  }

  /// While following you, keep the zoom you chose — unless the map is zoomed far out
  /// (e.g. the map was re-created when the internet dropped): then zoom back in.
  bool get _keepZoom => trk.got && camZoom >= 12;

  /// Navigation zoom by speed: 18.3 walking / in town … 16.8 on the highway.
  double navZoom() {
    final s = trk.spd; // m/s
    if (s < 8) return 18.3; // < 30 km/h
    if (s < 17) return 17.8; // < 60 km/h
    if (s < 25) return 17.3; // < 90 km/h
    return 16.8;
  }

  /// How you travel: Bike / Train / Bus picked in the route options (car · train · bus · bike) wins,
  /// else the way picked in a place's details, else car. (Only the details choice was read before, so
  /// picking Bike still showed — and routed — a car.)
  String? travelBy() {
    if (rcMode == 'bike') return 'moto';
    if (rcMode == 'train' || rcMode == 'bus') return rcMode;
    return detChosen;
  }

  /// The vehicle drawn for you while navigating: car, bike, bus, train, flight (walking = arrow).
  String navIcon() {
    final m = travelBy();
    if (m == 'moto' || m == 'bike') {
      // the bike chosen in Voice & navigation: one of the 3D riders (default the black one), or the simple top view
      final b = Store.ls('bikeIcon')?.toString();
      if (b == 'simple') return 'nav-bike';
      return 'nav-bike-${const {'b1', 'b2', 'b3', 'b4', 'b5', 'b6'}.contains(b) ? b : 'b1'}';
    }
    if (m == 'train') return 'nav-train';
    if (m == 'bus') return 'nav-bus';
    if (m == 'flight' || m == 'plane') return 'nav-flight';
    if (m == 'foot') return 'nav-arrow';
    // the car chosen in Voice & navigation: one of the 3D cars (default the black one), or the simple top view
    final c = Store.ls('carIcon')?.toString();
    if (c == 'simple') return 'nav-car';
    return 'nav-car-${const {'c1', 'c2', 'c3', 'c4', 'c5'}.contains(c) ? c : 'c1'}';
  }

  /// Re-centre: follow you again, zoomed in (and turned to the road ahead while navigating).
  void recentre() {
    trk.follow = true;
    final d = trk.disp ?? trk.pos;
    if (d != null) {
      final navigating = navOn || (trk.banner1.isNotEmpty && navTarget() != null);
      if (navigating) {
        trk.rotated = d.h != null;
        cam(CamReq(center: LL(d.a, d.o), zoom: navZoom(), bearing: d.h ?? 0, tilt: d.h != null ? 55 : 0, follow: navOn));
      } else {
        cam(CamReq(center: LL(d.a, d.o), zoom: math.max(16.0, camZoom)));
      }
    }
    notifyListeners();
  }

  /// Show the whole route while navigating; the 🎯 button goes back to following you.
  void navOverview() {
    trk.follow = false;
    final c = cands();
    final pos = trk.pos;
    if (c.isNotEmpty && c.first.p.pts.length > 1) {
      cam(CamReq(fit: [...c.first.p.pts, if (pos != null) LL(pos.a, pos.o)], bearing: 0, tilt: 0));
    } else {
      fit();
    }
    notifyListeners();
  }

  // ---------- GPS tracking & turn-by-turn ----------
  Future<void> startTrk({bool nav = false}) async {
    if (!await ensureLocation()) return;
    trk.on = true;
    trk.follow = true;
    trk.got = false;
    trk.arr.clear();
    trk.offN = 0;
    trk.fastT = nowMs();
    trk.banner1 = ''; // no banner while just showing your location
    trk.banner2 = '';
    notifyListeners();
    try {
      WakelockPlus.enable();
    } catch (_) {}
    _listen(nav);
  }

  /// The GPS stream: with [bg] it keeps running with the screen off / another app open (see [BgLocation]).
  void _listen(bool bg) {
    trk.sub?.cancel();
    Friends.i.tracking(true); // sharing stops its own GPS stream: it uses these fixes now
    trk.bg = bg && BgLocation.enabled;
    trk.sub = Geolocator.getPositionStream(locationSettings: BgLocation.settings(navigating: bg)).listen(onPos, onError: (e) {
      trk.banner1 = 'Location unavailable';
      trk.banner2 = 'Turn on Location (GPS) and allow location access for Tour Guide';
      notifyListeners();
      ensureLocation();
    });
  }

  /// Save the roads around the route for re-routing without signal (once per route, in the background).
  void _prepOffline() {
    final r = route;
    final p = r != null && r.pts.length > 1 ? r.pts : (tour != null ? [for (final l in tour!.legs) ...l.pts] : <LL>[]);
    if (p.length < 2) return;
    OfflineRouter.i.load(p).then((ok) {
      if (!ok && Net.online && (r?.km ?? 10) > 3) OfflineRouter.i.prepare(p);
    });
  }

  /// A petrol pump / charger / hotel chosen while navigating: go there first, then back to the trip ([endDetour]).
  void detourTo(Place p) {
    if (!trk.detour) trk.detourPrev = curTo;
    trk.detour = true;
    curTo = p;
    curRes = null;
    trk.rr = null;
    trk.rrT = 0;
    trk.offN = 0;
    Voice.i.reset();
    if (trk.pos != null) rerouteNav(p);
    toast('🧭 Going to ${p.n} first', btn: 'Resume trip', ms: 6000, fn: endDetour);
    notifyListeners();
  }

  void endDetour() {
    if (!trk.detour) return;
    trk.detour = false;
    curTo = trk.detourPrev;
    trk.detourPrev = null;
    curRes = null;
    trk.rr = null;
    trk.rrT = 0;
    Voice.i.reset();
    final t = navTarget();
    if (t != null && trk.pos != null) rerouteNav(t);
    notifyListeners();
  }

  /// Speed limit of the road at [s] metres along [p], and the "slow down" warning.
  void _limitCheck(Leg p, double s) {
    final c = p.cum;
    if (c == null || c.length < 2 || p.sl.isEmpty) {
      trk.limit = 0;
      trk.over = false;
      trk.overN = 0;
      return;
    }
    var lo = 0, hi = c.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (c[mid] <= s) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    final lim = p.limitAt(math.min(lo, c.length - 2));
    trk.limit = lim;
    final kmh = (trk.spd * 3.6).round();
    // at or above the limit: the speed circle turns red (like Google Maps); two fixes in a row, so one GPS jump
    // doesn't count. The spoken warning only when clearly over it.
    trk.overN = lim > 0 && kmh >= lim ? trk.overN + 1 : 0;
    trk.over = trk.overN >= 2;
    if (trk.over && kmh > lim + 5 && nowMs() - trk.slowT > 60000) {
      trk.slowT = nowMs();
      Voice.i.sayK('slow', n: '$lim');
    }
  }

  /// The nearest reported hazard ahead on the route (within 400 m), spoken ~300 m before.
  void _hazardCheck(Leg p, double s, ({double a, double o, double acc, double? h}) pos) {
    trk.hzType = '';
    trk.hzId = '';
    final me = LL(pos.a, pos.o);
    Hazards.i.refresh(me);
    for (final h in Hazards.i.near(me, 1.2)) {
      // reported on the other side of a divided road (driving the other way)
      if (h.h != null && pos.h != null && Hazards.turn(h.h!, pos.h!) > 70) continue;
      final q = proj(p, h.lat, h.lng, near: s);
      if (q.d > 40) continue;
      final ahead = q.s - s;
      if (ahead < 0 || ahead > 400) continue;
      if (trk.hzType.isEmpty || ahead < trk.hzIn) {
        trk
          ..hzType = h.type
          ..hzId = h.id
          ..hzIn = ahead;
      }
      if (ahead <= 320) Voice.i.once('hz:${h.id}', h.type);
    }
  }

  @override
  void stopTrk() {
    _gpsF.reset();
    _spdT?.cancel();
    Crossings.i.stop();
    _onLeg = null;
    if (trk.on && dest != null && dest!.track.isNotEmpty) storeTrip(dest!);
    trk.on = false;
    navOn = false;
    trk.sub?.cancel();
    trk.sub = null;
    Friends.i.tracking(false); // sharing with friends goes on with its own GPS stream
    trk.bg = false;
    trk.limit = 0;
    trk.over = false;
    trk.hzType = '';
    Hazards.i.show(false);
    MapExtras.i.clear('fuel');
    try {
      WakelockPlus.disable();
    } catch (_) {}
    trk.disp = null;
    trk.rr = null;
    trk.offN = 0;
    if (trk.rotated) {
      trk.rotated = false;
      cam(CamReq(bearing: 0, tilt: 0)); // back to north-up
    }
    updDist();
    notifyListeners();
  }

  /// The 🧭 button: live navigation (or just your location when no trip is open) → stop; re-centre when the map was moved.
  void trkButton() {
    if (!trk.on) {
      // with a trip open, go straight to the full-screen live navigation (no extra "Start" step)
      if (dest != null && !dest!.done && (navTarget() != null || route != null)) {
        startNavigation();
        return;
      }
      startTrk();
    } else if (!trk.follow) {
      recentre();
      return;
    } else {
      navOn ? exitNavigation() : stopTrk();
    }
    notifyListeners();
  }

  /// Remember the road actually travelled on the open trip (used for the trip video).
  void recTrack(Position c) {
    final d = dest;
    if (d == null || d.done || c.accuracy > 60) return;
    if (d.dFrom.isNotEmpty && today().compareTo(d.dFrom) < 0) return; // trip hasn't started yet
    final p = LL(c.latitude, c.longitude);
    if (d.track.isNotEmpty && havLL(d.track.last, p) < .04) return; // a point every ~40 m
    d.track.add(p);
    if (d.track.length % 20 == 0) storeTrip(d); // keep it safe on the phone (drafts are kept when saved)
  }

  void mapMovedByUser() {
    if (trk.on && trk.follow) {
      trk.follow = false;
      notifyListeners();
    }
  }

  /// Direction of the road at [s] metres along [p] (looking ~15 m ahead, so a bend turns the vehicle as it
  /// enters it, like Google Maps).
  double? _roadHeading(Leg p, double s) {
    prep(p);
    final c = p.cum!;
    if (p.pts.length < 2 || p.len <= 0) return null;
    LL at(double x) {
      x = x.clamp(0.0, p.len).toDouble();
      var lo = 1, hi = c.length - 1;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (c[mid] < x) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      final seg = c[lo] - c[lo - 1];
      final t = seg > 0 ? (x - c[lo - 1]) / seg : 0.0;
      final a0 = p.pts[lo - 1], b0 = p.pts[lo];
      return LL(a0.a + (b0.a - a0.a) * t, a0.o + (b0.o - a0.o) * t);
    }

    final a0 = at(s - 3), b0 = at(s + 15);
    if (havLL(a0, b0) * 1000 < 2) return null;
    return bearing(a0, b0);
  }

  void prep(Leg p) {
    if (p.cum != null && p.cum!.length == p.pts.length) return;
    final c = <double>[0];
    for (var i = 1; i < p.pts.length; i++) {
      c.add(c[i - 1] + havLL(p.pts[i - 1], p.pts[i]) * 1000);
    }
    p.cum = c;
    p.len = c.last;
  }

  /// The point of [p] nearest to (a, o): distance off the road [d] (m), metres along it [s], and the point.
  /// [near]: where you were on this road last time (metres along it). Then only the road from 300 m behind to
  /// 2 km ahead is searched (a few dozen segments instead of every one of thousands on a long route); the
  /// whole road is searched only when nothing close is found there.
  ///
  /// [h]: the way you are driving. The two sides of a divided road are only a few metres apart, less than the GPS
  /// error: the side that goes your way is chosen, not simply the nearest line.
  ({double d, double s, double a, double o}) proj(Leg p, double a, double o, {double? near, double? h}) {
    prep(p);
    final n = p.pts.length - 1;
    if (near != null && n > 64) {
      final c = p.cum!;
      final w = _projRange(p, a, o, _cumIdx(c, near - 300), _cumIdx(c, near + 2000) + 1, h);
      if (w.d <= 60) return w;
    }
    return _projRange(p, a, o, 0, n, h);
  }

  /// Index of the last point at or before [m] metres along (binary search on the running totals).
  static int _cumIdx(List<double> c, double m) {
    var lo = 0, hi = c.length - 1;
    if (m <= 0) return 0;
    if (m >= c[hi]) return hi;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (c[mid] <= m) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  ({double d, double s, double a, double o}) _projRange(Leg p, double a, double o, int from, int to, [double? h]) {
    final k = math.cos(a * math.pi / 180) * 111320;
    const kk = 110540.0;
    var best = (d: 1e9, s: 0.0, a: a, o: o);
    var bestC = 1e9;
    for (var i = math.max(0, from); i < math.min(to, p.pts.length - 1); i++) {
      final aa = p.pts[i], bb = p.pts[i + 1];
      final ax = (aa.o - o) * k, ay = (aa.a - a) * kk, dx = (bb.o - aa.o) * k, dy = (bb.a - aa.a) * kk;
      final l2 = dx * dx + dy * dy;
      final t = l2 > 0 ? (-(ax * dx + ay * dy) / l2).clamp(0.0, 1.0).toDouble() : 0.0;
      final px = ax + t * dx, py = ay + t * dy, d = math.sqrt(px * px + py * py);
      // a line that goes the other way counts as 25 m further off
      final c = h != null && l2 > 0 && angDiff(math.atan2(dx, dy) * 180 / math.pi, h) > 100 ? d + 25 : d;
      if (c >= bestC) continue;
      bestC = c;
      best = (d: d, s: p.cum![i] + t * (p.cum![i + 1] - p.cum![i]), a: a + py / kk, o: o + px / k);
    }
    return best;
  }

  static const _arw = {
    'left': '↰',
    'right': '↱',
    'slight left': '↖',
    'slight right': '↗',
    'sharp left': '↰',
    'sharp right': '↱',
    'uturn': '⤸',
    'straight': '↑'
  };
  String arrow(RStep t) => t.y == 'arrive'
      ? '🏁'
      : (t.y == 'roundabout' || t.y == 'rotary')
          ? '⟳'
          : (_arw[t.m] ?? '↑');

  /// Trip Mode on/off (the chip in the map's search bar).
  void setTripMode(bool v) {
    if (v == tripMode) return;
    tripMode = v;
    Store.lsSet('tripMode', v ? null : 'off');
    trk.rr = null;
    selected = -1;
    closeDetail();
    render();
    if (!v) {
      fit();
      // searched with Trip Mode on from close by (no road route then): get the road now
      final d = dest;
      if (d != null && d.from != null && (route == null || route!.pts.isEmpty) && Net.online && !busy) reroute();
    } else if (route != null) {
      fitRoute();
    }
    if (v && dest != null && dest!.places.isEmpty) fetchPlacesNow(); // searched with Trip Mode off
    toast(v
        ? '🧭 Trip Mode on: places to visit, best visiting order and entry point'
        : '📍 Trip Mode off: just the road from your start to ${dest?.name ?? 'the destination'}');
  }

  Place? navTarget() {
    if (!tripMode) return curTo ?? destPlace();
    final n = nextIdx();
    return curTo ?? (n >= 0 ? order[n].p : null);
  }

  List<({Leg p, Place to, List<RStep> steps, double min})> cands() {
    final c = <({Leg p, Place to, List<RStep> steps, double min})>[];
    final tg = navTarget();
    if (trk.rr != null && trk.rr!.to == tg) c.add(trk.rr!);
    if (curTo != null) {
      final r = curRes;
      if (r != null && r.leg != null) c.add((p: r.leg!, to: curTo!, steps: r.steps, min: r.dur));
      return c;
    }
    final ni = nextIdx();
    final tl = tour != null && ni >= 0 && ni < tour!.legs.length ? tour!.legs[ni] : null;
    if (tl != null && !tl.straight) c.add((p: tl, to: order[ni].p, steps: tl.steps, min: tl.min));
    if (route != null && dest != null && route!.pts.length > 1) {
      c.add((
        p: route!,
        to: !tripMode ? destPlace()! : Place(n: start != null ? start!.n : dest!.name, a: dest!.lat, o: dest!.lng),
        steps: route!.steps,
        min: route!.min
      ));
    }
    return c;
  }

  /// Travel mode used for navigation: the one chosen in the place details (car when it was train/bus).
  String navMode() {
    final m = travelBy();
    return m == 'bike' || m == 'foot' || m == 'moto' ? m! : 'car';
  }

  /// New route from where you are now to [t], like Google Maps:
  ///  - after a missed turn / a different road ([check] = false): always switch to the fastest route from here;
  ///  - every few minutes while on the route ([check] = true): switch only when another route is clearly faster.
  void rerouteNav(Place t, {bool check = false}) {
    final now = nowMs(), pos = trk.pos;
    if (pos == null || trk.rrBusy) return;
    if (!check && now - trk.rrT < 8000) return;
    trk.rrT = now;
    trk.rrBusy = true;
    if (!check) Crossings.i.left(_onLeg, LL(pos.a, pos.o), pos.h);
    final m = navMode();
    final here = LL(pos.a, pos.o);
    final off = !Net.online;
    final Future<List<Leg>> job = off
        // no signal: work the way out on the phone, on the roads saved around the route
        ? OfflineRouter.i.route(here, t.ll).then((l) => l == null ? <Leg>[] : [Crossings.i.apply(l)])
        : (m == 'car' || m == 'moto')
        ? roads.routes(Pt('My location', pos.a, pos.o), Pt(t.n, t.a, t.o), const [],
                tm: m == 'moto' ? 'motorcycle' : 'car')
            .then((l) => List<Leg>.from(l))
        : roads.legs(m, [here, t.ll], nocache: true).then((l) => l.whereType<Leg>().toList());
    job.then((l) {
      trk.rrBusy = false;
      if (!trk.on || l.isEmpty) return;
      // car / bike: the best road to travel comes first (Routing.rank); walking / cycling: fastest first
      if (l.isEmpty || l.first is! RouteAlt) l.sort((x, y) => x.min.compareTo(y.min));
      final b = l.first;
      if (b.pts.length < 2) return;
      final via = b is RouteAlt && b.via.isNotEmpty ? ' via ${b.via}' : '';
      if (check) {
        final save = trk.remMin - b.min;
        if (save < math.max(3, trk.remMin * .08)) return; // current route is still good
        trk.rr = (p: b, to: t, steps: b.steps, min: b.min);
        toast('⚡ Faster route found$via — saves ${fmt(save)}', ms: 7000);
        Voice.i.sayK('faster');
      } else {
        trk.rr = (p: b, to: t, steps: b.steps, min: b.min);
        toast('🔄 Re-routed$via · ${fmt(b.min)} to ${t.n}${off ? ' (offline, on the saved roads)' : ''}', ms: 5000);
      }
      trk.offN = 0;
      navUpdate();
    }).catchError((_) {
      trk.rrBusy = false;
    });
  }

  @override
  void navUpdate() {
    final pos = trk.pos;
    if (pos == null) return;
    ({({Leg p, Place to, List<RStep> steps, double min}) c, ({double d, double s, double a, double o}) r})? best;
    for (final c in cands()) {
      if (c.p.pts.length < 2) continue;
      final r = proj(c.p, pos.a, pos.o, near: _lastS[c.p], h: trk.spd > 2 ? pos.h : null);
      _lastS[c.p] = r.s;
      if (best == null || r.d < best.r.d) best = (c: c, r: r);
    }
    trk.disp = (a: pos.a, o: pos.o, acc: pos.acc, h: pos.h);
    final tgt = navTarget();
    final wasOff = trk.navOff;
    final canReroute = Net.online || OfflineRouter.i.ready;
    // On the route? Allow for GPS error; a single bad fix doesn't count as leaving the route.
    final tol = math.max(35.0, pos.acc * .8 + 15);
    var onRoute = best != null && best.r.d <= tol;
    if (onRoute) {
      trk.offN = 0;
    } else if (best != null && best.r.d <= tol * 3 && trk.offN < 2) {
      trk.offN++;
      onRoute = true; // wait for one more fix before re-routing
    } else {
      trk.offN++;
    }
    trk.navLeg = null;
    trk.snap = false;
    trk.navHint = '';
    trk.navLanes = '';
    trk.navMod = '';
    if (best != null && onRoute) {
      final c = best.c, r = best.r, p = c.p;
      trk
        ..navLeg = p
        ..navS = r.s;
      _onLeg = p;
      // on the road: drawn on it, pointing along it (turns follow the road's own bends, not GPS noise)
      if (r.d < 30) {
        trk.disp = (a: r.a, o: r.o, acc: pos.acc, h: _roadHeading(p, r.s) ?? pos.h);
        trk.snap = true;
      }
      final rem = math.max(0.0, p.len - r.s);
      var sum = 0.0;
      final ds = <double>[];
      for (final t in c.steps) {
        ds.add(sum);
        sum += t.d;
      }
      final sc = sum > 0 ? p.len / sum : 1.0;
      RStep? nx;
      var nd = 0.0, nj = -1;
      for (var j = 1; j < c.steps.length; j++) {
        final sj = ds[j] * sc;
        if (sj > r.s + 8) {
          nx = c.steps[j];
          nd = sj - r.s;
          nj = j;
          break;
        }
      }
      // spoken directions (1 km, 300 m and at the turn), speed limit, hazards ahead
      if (navOn && nx != null) Voice.i.navTurn(p, nj, nx, nd);
      trk.offline = p.src == 'offline';
      _limitCheck(p, r.s);
      _hazardCheck(p, r.s, pos);
      trk.banner1 = nx != null ? '${arrow(nx)} ${nx.x} · in ${dist(nd)}' : '↑ Follow the blue route';
      trk.remMin = c.min * (p.len > 0 ? rem / p.len : 0);
      trk.banner2 = '${dist(rem)} · ~${fmt(trk.remMin)} to ${c.to.n} · GPS ±${pos.acc.round()} m';
      trk
        ..navOff = false
        ..navArrow = nx != null ? arrow(nx) : '↑'
        ..navText = nx != null ? nx.x : 'Follow the route'
        ..navIn = nx != null ? dist(nd) : ''
        ..navTo = c.to.n
        ..remKm = rem / 1000;
      // flyover / service road and lanes: shown from 1.5 km before the turn
      if (nx != null && nd < 1500) {
        trk
          ..navHint = nx.h
          ..navLanes = nx.ln
          ..navMod = nx.m;
      }
      // every 5 minutes: is there a faster way now (traffic changed)?
      if (Net.online && trk.remMin > 10 && nowMs() - trk.fastT > 300000) {
        trk.fastT = nowMs();
        rerouteNav(c.to, check: true);
      }
      final eta = DateTime.now().add(Duration(minutes: trk.remMin.isFinite ? trk.remMin.round() : 0));
      NextStopWidget.update('${trk.detour ? 'Detour' : 'Next stop'}: ${c.to.n}', '${fmt(trk.remMin)} · ${dist(rem)} · arrive ${hm(eta)}');
    } else if (tgt != null) {
      final dd = hav(pos.a, pos.o, tgt.a, tgt.o) * 1000;
      trk.limit = 0;
      trk.over = false;
      trk.hzType = '';
      trk.banner1 = best != null && canReroute
          ? '🔄 Off route · finding the fastest way to ${tgt.n}…'
          : 'Head ${compass(bearing(LL(pos.a, pos.o), tgt.ll))} to ${tgt.n}';
      trk.banner2 = '${dist(dd)} straight-line${Net.online ? '' : (OfflineRouter.i.ready ? ' · offline: re-routing on the roads saved on your phone' : ' · offline: re-routing needs internet, follow the saved blue route')}';
      final finding = best != null && canReroute;
      if (finding && !wasOff && navOn) Voice.i.sayK('reroute');
      trk
        ..navOff = finding
        ..navArrow = finding ? '⟲' : '↑'
        ..navText = finding ? 'Finding the fastest way to ${tgt.n}…' : 'Head ${compass(bearing(LL(pos.a, pos.o), tgt.ll))} to ${tgt.n}'
        ..navIn = dist(dd)
        ..navTo = tgt.n
        ..remKm = dd / 1000;
      if (canReroute) rerouteNav(tgt);
    } else {
      // only your location (no place to navigate to): no banner, the blue dot is enough
      trk.banner1 = '';
      trk.banner2 = '';
      trk
        ..navArrow = ''
        ..navText = ''
        ..navIn = ''
        ..navTo = ''
        ..navOff = false;
    }
    final n0 = nextIdx();
    if (n0 >= 0) {
      final p0 = order[n0].p, k = p0.key;
      final dm = hav(pos.a, pos.o, p0.a, p0.o) * 1000;
      // live navigation: the place is marked visited once you have stopped there (not while driving past it)
      final auto = navOn && autoVisit && !(dest?.done ?? false);
      if (dm < math.max(60, pos.acc) && !trk.arr.contains(k)) {
        trk.arr.add(k);
        if (!auto || trk.spd >= 3) {
          toast('📍 You reached ${p0.n}', btn: 'Mark visited', ms: 12000, fn: () => markViewed(p0));
        }
        if (navOn) Voice.i.once('arr:$k', 'arrived', p: p0.n);
        GroupTrip.i.arrivedAt(k); // the group sees who reached which stop
        if (Voice.i.autoGuide) {
          // audio guide: read the place's description aloud
          Details.placeInfo(p0, dest?.name ?? '', det).then((o) {
            if (o.text.isNotEmpty && !Voice.i.reading) Voice.i.read(o.text);
          }).catchError((_) {});
        }
      }
      if (auto && trk.arr.contains(k) && !isV(p0) && dm < math.max(150, pos.acc) && trk.spd < 3) _autoVisit(p0);
    }
    // a detour (petrol pump, hotel…) reached: offer to go back to the trip
    final dt = curTo;
    if (trk.detour && dt != null && hav(pos.a, pos.o, dt.a, dt.o) * 1000 < math.max(60, pos.acc) && !trk.arr.contains('dt:${dt.key}')) {
      trk.arr.add('dt:${dt.key}');
      Voice.i.once('arr:dt:${dt.key}', 'arrived', p: dt.n);
      toast('📍 You reached ${dt.n}', btn: 'Resume trip', ms: 30000, fn: endDetour);
    }
    notifyListeners();
  }

  /// Mark places visited by themselves when live navigation reaches them (Settings → Navigation).
  bool get autoVisit => Store.ls('autoVisit') != 'off';
  set autoVisit(bool v) {
    Store.lsSet('autoVisit', v ? null : 'off');
    notifyListeners();
  }

  /// Reached [p] while navigating: visited — and navigation goes on to the next place.
  void _autoVisit(Place p) {
    final k = p.key;
    viewed[k] = Viewed(p.n, nowMs(), dest?.name ?? '', p.a, p.o);
    lsSet();
    render();
    HapticFeedback.mediumImpact();
    Future.microtask(navUpdate); // the next place becomes the target
    toast('✅ Reached ${p.n} — marked as visited', btn: 'Undo', ms: 10000, fn: () {
      viewed.remove(k);
      lsSet();
      render();
      if (trk.on) navUpdate();
    });
  }

  void onPos(Position c) {
    final pv = trk.pos;
    final acc = c.accuracy > 0 ? c.accuracy : 30.0;
    // below ~3 km/h is GPS drift while standing (or walking a bike): shown as 0
    final spd = c.speed.isNaN || c.speed < .8 ? 0.0 : c.speed;
    _spdT?.cancel();
    _spdT = Timer(const Duration(seconds: 3), () {
      if (trk.on && trk.spd > 0) {
        trk.spd = 0;
        trk.over = false;
        trk.overN = 0;
        notifyListeners();
      }
    });
    // smoothed position (Kalman): steady at walking speed, follows at once when driving
    final f = _gpsF.add(c.latitude, c.longitude, acc, spd, c.timestamp.millisecondsSinceEpoch);
    double? h;
    if (!c.heading.isNaN && c.speed > 0.7) {
      h = c.heading;
    } else if (pv != null) {
      final mv = hav(pv.a, pv.o, f.a, f.o) * 1000;
      h = (mv > 8 && mv > acc / 2) ? bearing(LL(pv.a, pv.o), LL(f.a, f.o)) : pv.h;
    }
    trk.pos = (a: f.a, o: f.o, acc: acc, h: h);
    trk.spd = spd;
    gpsPos = Pt('My location', f.a, f.o);
    Friends.i.gps(c.latitude, c.longitude, c);
    recTrack(c);
    navUpdate();
    // learns road crossings the map does not have (only when driving or riding)
    if (navMode() == 'car' || navMode() == 'moto') {
      final me = LL(c.latitude, c.longitude);
      Crossings.i.fix(Fix(me, c.heading, spd, acc, c.timestamp.millisecondsSinceEpoch), trk.navLeg ?? _onLeg);
      Crossings.i.refresh(me);
    }
    updDist();
    if (trk.follow) {
      final d = trk.disp ?? trk.pos!;
      final navigating = trk.banner1.isNotEmpty && navTarget() != null;
      if (navigating && d.h != null) {
        // like Google Maps: the map turns so the road ahead is "up", tilted a little
        trk.rotated = true;
        // like Google Maps: close in town, a little further out at highway speed
        final z = navZoom();
        cam(CamReq(center: LL(d.a, d.o), zoom: (!navOn && _keepZoom) || (navOn && (z - camZoom).abs() < .5 && camZoom >= 12) ? null : z,
            bearing: d.h, tilt: 55, follow: navOn));
      } else {
        if (trk.rotated && !navigating) {
          trk.rotated = false;
          cam(CamReq(center: LL(d.a, d.o), zoom: _keepZoom ? null : 15.5, bearing: 0, tilt: 0));
        } else {
          cam(CamReq(center: LL(d.a, d.o), zoom: _keepZoom ? null : 15.5));
        }
      }
    }
    trk.got = true;
    notifyListeners();
  }
}
