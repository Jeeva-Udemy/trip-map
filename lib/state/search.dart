part of 'app_state.dart';

/// Search (start → stops → destination), stops, offline save and the trip planner.
mixin SearchM on AppBase, TripsM {
  // ---- stops between start and destination (like Google Maps) ----
  String stopSig() => stp.map((x) => x.q.trim()).where((s) => s.isNotEmpty).join('|');

  @override
  void stopsFromTrip(Trip? d) {
    stp = (d?.stops ?? []).map((p) => StopEdit(p.name, p)).toList();
    notifyListeners();
  }

  void addStop() {
    if (stp.length >= 5) return;
    stp.add(StopEdit('', null));
    notifyListeners();
  }

  void removeStop(int i) {
    final had = stp[i].q.trim().isNotEmpty;
    stp.removeAt(i);
    notifyListeners();
    if (had) stopsChanged();
  }

  void moveStop(int i, int to) {
    final x = stp.removeAt(i);
    stp.insert(to, x);
    notifyListeners();
    stopsChanged();
  }

  void stopText(int i, String v) {
    stp[i].q = v;
    stp[i].p = null;
  }

  void stopsChanged() {
    if (dest != null && dest!.from != null && !busy && stp.every((x) => x.q.trim().isNotEmpty)) reroute();
  }

  void swap() {
    final a = q0Ctrl.text, b = qCtrl.text;
    q0Ctrl.text = b;
    qCtrl.text = a;
    stp = stp.reversed.toList();
    notifyListeners();
    toast('Start and destination swapped — tap Go');
  }

  Future<List<Pt>> geoStops(Pt bias) async {
    final l = stp.where((x) => x.q.trim().isNotEmpty).toList();
    return Future.wait(l.map((x) async {
      if (x.p != null && x.p!.name == x.q.trim()) return x.p!;
      try {
        final r = await Geo.geocode(x.q.trim(), bias, gpsPos);
        x.p = Pt(x.q.trim(), r.lat, r.lng);
        return x.p!;
      } catch (_) {
        throw 'Could not find the stop “${x.q.trim()}”. Check the spelling.';
      }
    }));
  }

  @override
  Future<void> reroute() async {
    final d = dest;
    if (d == null || d.from == null) return;
    if (!Net.online) {
      toast('Connect to the internet to change the stops');
      return;
    }
    final n = stp.where((x) => x.q.trim().isNotEmpty).length;
    busy = true;
    busyOn('search');
    loader(true, n > 0 ? 'Adding your stop${n > 1 ? 's' : ''}' : 'Updating the route',
        '${d.from!.name} → ${n > 0 ? '$n stop${n > 1 ? 's' : ''} → ' : ''}${d.name}');
    try {
      final s = await geoStops(Pt('', (d.from!.lat + d.lat) / 2, (d.from!.lng + d.lng) / 2));
      d.stops = s;
      d.stopSig = stopSig();
      final l = await roads.routes(d.from!, Pt(d.name, d.lat, d.lng), d.stops);
      if (l.isEmpty) throw 'No road route found through these stops.';
      d.route = TripRoute.make(l, 0);
      route = d.route;
      rcTr.clear();
      rcPend.clear();
      rcPre = null;
      if (rcMode != 'car') {
        rcMode = 'car';
        legs = [];
      }
      saveTrip(d);
      routeChanged();
      fitRoute();
      if (places.isNotEmpty) {
        loader(true, 'Planning your places on the road', 'Getting road distances and the best order…');
        await whenIdle(except: const {'search'});
      }
      toast('${n > 0 ? 'Route via $n stop${n > 1 ? 's' : ''} · ' : 'Road route · '}${fmt(route!.min)} · ${route!.km.toStringAsFixed(0)} km');
    } catch (e) {
      toast(errMsg(e, 'Could not update the route. Try again.'));
    } finally {
      busy = false;
      loader(false);
      busyOff('search');
    }
  }

  // ---- search ----
  /// "Route" on a name tapped on the map: the road from your start (or your location) to exactly that point.
  Future<void> routeToPick() async {
    final p = mapPick;
    if (p == null || busy) return;
    mapPick = null;
    focusPt = null;
    qCtrl.text = p.n;
    if (q0Ctrl.text.trim().isEmpty) q0Ctrl.text = 'My location';
    stp = [];
    await search(pre: GeoResult(p.n, p.ll.a, p.ll.o, p.kind == 'Dropped pin' ? 'Dropped pin' : (p.kind.isNotEmpty ? '${p.n} · ${p.kind}' : p.n)));
  }

  /// [pre]: the destination is already known (a place tapped on the map) — no look-up by name, and always a road route.
  Future<void> search({GeoResult? pre}) async {
    if (busy) return;
    // "12.12345, 78.12345" in the destination box (a dropped pin): go to exactly that point
    final cm = RegExp(r'^\s*(-?\d{1,2}(?:\.\d+)?)\s*,\s*(-?\d{1,3}(?:\.\d+)?)\s*$').firstMatch(qCtrl.text);
    if (pre == null && cm != null) {
      final la = double.parse(cm.group(1)!), lo = double.parse(cm.group(2)!);
      if (la.abs() <= 90 && lo.abs() <= 180) pre = GeoResult(qCtrl.text.trim(), la, lo, 'Dropped pin');
    }
    final fx = <String>[];
    bool me(String t) => t.trim().toLowerCase() == 'my location';
    final fq = pre != null || me(qCtrl.text) ? null : AC.fix(qCtrl.text.trim(), gpsPos),
        f0 = me(q0Ctrl.text) ? null : AC.fix(q0Ctrl.text.trim(), gpsPos);
    if (fq != null) {
      AC.use(fq);
      qCtrl.text = fq.n;
      fx.add(fq.n);
    }
    if (f0 != null) {
      AC.use(f0);
      q0Ctrl.text = f0.n;
      fx.add(f0.n);
    }
    if (fx.isNotEmpty) toast('Showing results for ${fx.join(' and ')}');
    final q = qCtrl.text.trim(), q0 = q0Ctrl.text.trim();
    if (pre == null && dest != null && dest!.from != null && Net.online && dest!.q == q && dest!.q0 == q0 && stopSig() != dest!.stopSig) {
      await reroute();
      return;
    }
    // a start on its own (e.g. "My location") does not list the places around you — a destination is needed
    if (q.isEmpty) {
      say(q0.isNotEmpty ? 'Start set to ${me(q0) ? 'your location' : q0}. Now enter a destination and tap Go.' : 'Enter a destination.');
      return;
    }
    note = '';
    if (!Net.online) {
      final d = findSaved(q);
      if (d != null) {
        note = 'Offline: opened your saved copy.';
        openSaved(d);
      } else {
        say('You are offline. Only saved trips open without internet — open one from the Trip tab.');
      }
      return;
    }
    // "My location" as start or destination: make sure we have a GPS fix first
    if ((me(q) || me(q0)) && await liveFix() == null) {
      if (me(q)) {
        say('Could not get your live location. Allow location access, or type a place.');
        return;
      }
    }
    busy = true;
    busyOn('search');
    loader(true, 'Finding ${q.isNotEmpty ? q : 'places near you'}', 'Getting the location…');
    say('Searching…');
    try {
      Trip d;
      GeoResult dr;
      if (pre != null) {
        dr = pre;
      } else if (q.isNotEmpty && !(me(q) && gpsPos != null)) {
        dr = await Geo.geocode(q, null, gpsPos);
        if (Geo.lastApprox.isNotEmpty) {
          toast('Couldn’t find “$q” exactly — showing ${Geo.lastApprox}. Pick it from the suggestions while typing, '
              'or add the area (e.g. “$q, ${Geo.lastApprox}”).',
              ms: 9000);
        }
      } else {
        dr = GeoResult(q.isNotEmpty ? 'My location' : 'Near me', gpsPos!.lat, gpsPos!.lng, '');
      }
      d = Trip()
        ..name = dr.name
        ..label = dr.label
        ..lat = dr.lat
        ..lng = dr.lng
        ..alts = dr.alts;
      Pt? s;
      if (q0.isNotEmpty && !me(q0)) {
        final r = await Geo.geocode(q0, Pt(d.name, d.lat, d.lng), gpsPos);
        s = Pt(r.name, r.lat, r.lng, r.label);
      } else {
        s = gpsPos == null ? null : Pt('My location', gpsPos!.lat, gpsPos!.lng);
      }
      // our database holds tourist places only: searched in Trip Mode, not for a plain A → B route
      final p = !tripMode
          ? <Place>[]
          : await () {
              say('Finding tourist places in ${d.name}…');
              loader(true, 'Finding tourist places in ${d.name}', 'Searching our database…');
              return Places.fetchPlaces(d.lat, d.lng, radius, (st, l) {
                loaderSrc(st, l);
                msg = 'Finding tourist places in ${d.name}…';
                msgSrc = Map.of(st);
                msgCount = l.length;
                notifyListeners();
              }, q: q, signedIn: Auth.signedIn && Auth.tokValid(), myPlaces: myPlaces());
            }();
      d.places = p;
      d.route = null;
      d.from = s == null ? null : Pt(s.name, s.lat, s.lng, s.label);
      // Trip Mode: a start closer than 3 km means you are already there (the places around are listed).
      // Trip Mode off: always the road to the destination, however near (like Google Maps).
      if (s != null && hav(s.lat, s.lng, d.lat, d.lng) >= (tripMode && pre == null ? 3 : .05)) {
        final ns = stp.where((x) => x.q.trim().isNotEmpty).length;
        say('Finding the road route…');
        loader(true, 'Planning the road route',
            '${s.name.isNotEmpty ? s.name : 'Start'} → ${ns > 0 ? '$ns stop${ns > 1 ? 's' : ''} → ' : ''}${d.name}');
        final stops = await geoStops(Pt('', (s.lat + d.lat) / 2, (s.lng + d.lng) / 2));
        if (stops.isNotEmpty) {
          d.stops = stops;
          d.stopSig = stopSig();
        }
        try {
          final l = await roads.routes(s, Pt(d.name, d.lat, d.lng), d.stops);
          if (l.isNotEmpty) d.route = TripRoute.make(l, 0);
        } catch (_) {}
      }
      d.sel = null;
      d.q = q;
      d.q0 = q0;
      AC.remember(d.name, d.lat, d.lng, d.label != d.name ? d.label : '');
      if (d.from != null && d.from!.name != 'My location') {
        AC.remember(d.from!.name, d.from!.lat, d.from!.lng, d.from!.label);
      }
      final fn = Geo.farNote(d.from, Pt(d.name, d.lat, d.lng));
      d = mkTrip(d, draft: true);
      note = fn;
      if (Places.partial) {
        note += 'Our database could not be reached, so this is the list saved on your phone. ';
      }
      load(d);
      // the road through the places, road distances and opening hours: loaded under the card in the middle
      if (d.places.isNotEmpty) {
        loader(true, d.route != null ? 'Planning your places on the road' : 'Planning your visit',
            'Getting road distances and the best order…');
        await whenIdle(except: const {'search'});
      }
      sheet('half');
      barMinReq.value = true;
      if (d.places.isEmpty && tripMode) say('No tourist places in our database around ${d.name} yet. Try a bigger distance (the km button above the list), or suggest a missing place in Settings.');
    } catch (e) {
      final m = errMsg(e, 'Search failed. Check your internet connection and tap Go again.');
      final sd = findSaved(q);
      if (sd != null) {
        note = '$m Showing your saved copy.';
        openSaved(sd);
      } else {
        say('$m${dest != null ? ' (Still showing your previous trip: ${dest!.name}.)' : ''}');
      }
    } finally {
      busy = false;
      loader(false);
      busyOff('search');
    }
  }

  /// Your current position: the live GPS dot while tracking, the last fix if it is recent, or a new fix.
  Future<Pt?> liveFix() async {
    final t = trk.pos;
    if (trk.on && t != null) return gpsPos = Pt('My location', t.a, t.o);
    if (gpsPos != null && nowMs() - gpsT < 120000) return gpsPos;
    busyOn('gps');
    try {
      return await getGps();
    } finally {
      busyOff('gps');
    }
  }

  /// 📍 next to Start: use my location.
  Future<void> gpsStart() async {
    say('Getting your location…');
    busyOn('gps');
    final p = await getGps();
    busyOff('gps');
    if (p == null) return; // getGps already told the user why
    q0Ctrl.text = 'My location';
    // don't list the places near you — wait for a destination
    say(qCtrl.text.trim().isEmpty
        ? 'Start set to your location. Now enter a destination and tap Go.'
        : 'Start set to your location. Tap Go.');
  }

  /// "Set start on map": the next tap on the map becomes the start.
  void setStartAt(LL p) {
    start = Place(n: 'Chosen point', a: p.a, o: p.o);
    picking = false;
    selected = -1;
    render();
  }

  /// Trip Mode turned on for a destination searched with it off: look up its tourist places now.
  @override
  Future<void> fetchPlacesNow() async {
    final d = dest;
    if (d == null || d.places.isNotEmpty || busy) return;
    if (!Net.online) {
      say('Finding tourist places needs internet.');
      return;
    }
    busy = true;
    busyOn('search');
    loader(true, 'Finding tourist places in ${d.name}', 'Searching our database…');
    try {
      final p = await Places.fetchPlaces(d.lat, d.lng, radius, (st, l) => loaderSrc(st, l),
          q: d.q, signedIn: Auth.signedIn && Auth.tokValid(), myPlaces: myPlaces());
      if (dest != d) return;
      d.places = p;
      load(d);
      if (p.isNotEmpty) {
        loader(true, 'Planning your visit', 'Getting road distances and the best order…');
        await whenIdle(except: const {'search'});
      }
      sheet('half');
      if (p.isEmpty) say('No tourist places in our database around ${d.name} yet. Try a bigger distance (the km button above the list), or suggest a missing place in Settings.');
    } catch (e) {
      say(errMsg(e, 'Could not load the tourist places. Check your internet and try again.'));
    } finally {
      busy = false;
      loader(false);
      busyOff('search');
    }
  }

  @override
  void loadFeesFor(Trip d) {
    Places.loadFees(d.lat, d.lng).then((f) {
      if (f == null || dest != d) return;
      if (Places.applyFees(d.places, f)) notifyListeners();
    });
  }

  void reset() {
    Store.lsSet('cur:$uid', null);
    Store.lsSet('gc', null);
    if (trk.on) stopTrk();
    q0Ctrl.text = '';
    qCtrl.text = '';
    stp = [];
    unloadMap();
    initRegion();
  }

  // ---- offline save: route + tour + photos + places + map tiles ----
  Future<void> saveOffline(Future<int> Function(List<LL> pts, List<List<LL>> paths, void Function(String) prog) tiles) async {
    final d = dest;
    if (d == null || places.isEmpty) {
      say('Search a destination first.');
      return;
    }
    if (!Net.online) {
      say('You are offline. Connect to the internet to save this area.');
      return;
    }
    busyOn('saveOffline');
    note = '';
    say('Saving the road route through all places…');
    loader(true, 'Saving “${d.name}” for offline', 'Saving the road route through all places…');
    try {
      await buildTour();
      say('Saving photos and details…');
      loader(true, null, 'Saving photos and details…');
      await Future.wait(active().take(25).map((p) async {
        try {
          final o = await Details.wiki(p.n, d.name, det);
          await Future.wait(o.photos.take(3).map(precacheUrl));
        } catch (_) {}
      }));
      final rec = d.copy()
        ..det = Map.of(det)
        ..draft = false;
      final m = rec.toJson()..['saved'] = nowMs();
      await Store.put('d', d.name, m);
      say('Saving map tiles…');
      loader(true, null, 'Saving map tiles…');
      final pts = [...active().map((p) => p.ll), if (start != null) start!.ll, LL(d.lat, d.lng)];
      final paths = <List<LL>>[
        if (route != null && route!.pts.isNotEmpty) route!.pts,
        if (tour != null) ...tour!.legs.where((l) => !l.straight).map((l) => l.pts),
      ];
      final n = await tiles(pts, paths, (t) {
        say(t);
        loader(true, null, t);
      });
      // the roads around the route, for re-routing with no signal
      if (route != null && route!.pts.length > 1) {
        await OfflineRouter.i.prepare(route!.pts, prog: (t) {
          say(t);
          loader(true, null, t);
        });
      }
      final straight = tour?.legs.where((l) => l.straight).length ?? 0;
      say('Saved “${d.name}” for offline: ${places.length} places, road route through all of them'
          '${straight > 0 ? ' (except $straight leg${straight > 1 ? 's' : ''})' : ''}'
          '${n >= 0 ? ', and the map for $n area${n == 1 ? '' : 's'}' : ' (map tiles are saved only in the phone app)'}. Tap 🧭 on the trip to navigate with GPS, even without internet.');
    } catch (e) {
      say('Saving did not finish: $e');
    } finally {
      busyOff('saveOffline');
      loader(false);
    }
  }

  /// Set by the UI: downloads a photo into the image cache.
  Future<void> Function(String url) precacheUrl = (u) async {};

  // ================= Trip page planner =================
  Trip? tpD;
  Map<String, int> tpSel = {};
  Future<void>? tpRp;
  bool tpPart = false, tpLive = false, tpFromDb = false;
  int tpR = 10000;
  String tpQ = '', tpFar = '', tpMsg = '', tpHead = '';
  Map<String, String>? tpSrc;
  bool tpShown = false;

  Future<void> tFind(String s, String dq, String f, String t, int r) async {
    if (f.isEmpty || t.isEmpty) {
      tpMsg = 'Choose the From and To dates.';
      notifyListeners();
      return;
    }
    if (t.compareTo(f) < 0) {
      tpMsg = '“To date” must be on or after “From date”.';
      notifyListeners();
      return;
    }
    if (dq.isEmpty) {
      tpMsg = 'Enter a destination.';
      notifyListeners();
      return;
    }
    if (!Net.online) {
      tpMsg = 'Finding places needs internet. Trips you already planned are below and work offline.';
      notifyListeners();
      return;
    }
    busyOn('planner');
    loader(true, 'Finding $dq', 'Getting the location…');
    tpMsg = '';
    tpRp = null;
    tpD = null;
    tpSel = {};
    tpLive = true;
    tpShown = true;
    tpHead = 'Finding $dq…';
    tpSrc = null;
    notifyListeners();
    final dMe = dq.toLowerCase() == 'my location', sMe = s.isEmpty || s.toLowerCase() == 'my location';
    if (dMe || sMe) await liveFix();
    if (dMe && gpsPos == null) {
      loader(false);
      busyOff('planner');
      tpMsg = 'Could not get your live location. Allow location access, or type a destination.';
      tpShown = false;
      notifyListeners();
      return;
    }
    try {
      final dr = dMe ? GeoResult('My location', gpsPos!.lat, gpsPos!.lng, '') : await Geo.geocode(dq, null, gpsPos);
      final d = Trip()
        ..name = dr.name
        ..label = dr.label
        ..lat = dr.lat
        ..lng = dr.lng
        ..alts = dr.alts;
      Pt? sp;
      if (!sMe) {
        final r2 = await Geo.geocode(s, Pt(d.name, d.lat, d.lng), gpsPos);
        sp = Pt(r2.name, r2.lat, r2.lng, r2.label);
      } else {
        sp = gpsPos == null ? null : Pt('My location', gpsPos!.lat, gpsPos!.lng);
      }
      tpFar = Geo.farNote(sp, Pt(d.name, d.lat, d.lng));
      d.from = sp == null ? null : Pt(sp.name, sp.lat, sp.lng, sp.label);
      tpQ = dq;
      tpHead = 'Finding tourist places in ${d.name}…';
      loader(true, 'Finding tourist places in ${d.name}', 'Searching our database…');
      final p = await Places.fetchPlaces(d.lat, d.lng, r, (st, l) {
        loaderSrc(st, l);
        tpSrc = Map.of(st);
        if (l.isNotEmpty) {
          loader(false);
          d.places = l;
          tpD = d;
        }
        notifyListeners();
      }, q: dq, signedIn: Auth.signedIn && Auth.tokValid(), myPlaces: myPlaces());
      d.places = p;
      tpD = d;
      tpPart = Places.partial;
      tpLive = false;
      Reviews.i.loadNear(d.lat, d.lng, r: math.max(20000, r)); // ratings rank the list
      LocalServices.i.loadNear(d.lat, d.lng); // which places need a gate pass
      tpFromDb = Places.lastFromDb;
      tpR = r;
      if (sp != null && hav(sp.lat, sp.lng, d.lat, d.lng) >= 3) {
        final from = sp;
        tpRp = roads.routes(from, Pt(d.name, d.lat, d.lng), const []).then((l) {
          if (l.isNotEmpty) d.route = TripRoute.make(l, 0);
        }).catchError((_) {});
      }
    } catch (e) {
      tpLive = false;
      tpShown = tpD != null;
      tpMsg = errMsg(e, 'Search failed. Check your connection and try again.');
    } finally {
      loader(false);
      busyOff('planner');
      notifyListeners();
    }
  }

  Future<void> moreSources() async {
    final d = tpD;
    if (d == null) return;
    tpLive = true;
    tpFromDb = false;
    busyOn('planner');
    final keep = [...d.places];
    try {
      final p = await Places.fetchPlaces(d.lat, d.lng, tpR, (st, l) {
        tpSrc = Map.of(st);
        if (l.isNotEmpty) d.places = Places.mergeP([keep, l]);
        notifyListeners();
      }, live: true);
      d.places = Places.mergeP([keep, p]);
      tpPart = Places.partial;
    } catch (_) {}
    tpLive = false;
    busyOff('planner');
    notifyListeners();
  }

  Future<void> tShow(String f, String t) async {
    final d = tpD;
    final n = tpSel.length;
    if (d == null || n == 0) return;
    final nd = (Trip()
          ..dFrom = f
          ..dTo = t)
        .nDays;
    loader(true, 'Planning your trip', '$n places${nd > 1 ? ' over $nd days' : ''}');
    Timer(const Duration(seconds: 12), () => loader(false));
    if (tpRp != null) await tpRp;
    final tt = mkTrip(d, dFrom: f, dTo: t, sel: n == d.places.length ? null : Map.of(tpSel), useSel: true, draft: true);
    note = tpPart ? 'Our database could not be reached, so this is the list saved on your phone. ' : '';
    tpD = null;
    tpShown = false;
    openTrip(tt);
    for (var i = 0; i < 50 && tour == null && dest != null; i++) {
      await Future.delayed(const Duration(milliseconds: 200));
    }
    loader(false);
  }
}
