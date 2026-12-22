part of 'app_state.dart';

/// Trips, history, account and Google Drive backup.
mixin TripsM on AppBase {
  void load(Trip d) {
    viewed = d.viewed;
    dayF = -1;
    typeF = {};
    dest = d;
    places = d.places;
    route = d.route;
    det.addAll(d.det);
    tour = null;
    tourSig = '';
    trk.rr = null;
    closeDetail();
    start = entryFor(d, route);
    selected = -1;
    rcTr.clear();
    rcPend.clear();
    rcPre = null;
    fit();
    render();
    loadFeesFor(d);
    stopsFromTrip(d);
    // opening hours (closed days are planned around) and ratings of the places
    OpeningHours.i.loadFor(d.lat, d.lng, radius / 1000 + 5, d.places).then((_) {
      if (dest == d) render();
    });
    Reviews.i.loadNear(d.lat, d.lng);
    // rentals, guides and places that need a gate pass
    LocalServices.i.loadNear(d.lat, d.lng).then((_) => passCheck(d));
  }

  /// Tells the user once that a saved trip has places to book before going, and once more when the time to book is
  /// nearly over. Nothing more when the pass is ticked as booked.
  void passCheck(Trip d) {
    final f = passFn;
    if (f == null || dest?.id != d.id || d.draft || d.done || navOn) return;
    final l = LocalServices.i.toBook(d);
    if (l.isEmpty) return;
    final from = parseYmd(d.dFrom), now = DateTime.now();
    final left = from == null ? 999 : from.difference(DateTime(now.year, now.month, now.day)).inDays;
    final ids = [for (final x in l) '${x.s.id}${left <= x.s.daysBefore + 2 ? '!' : ''}']..sort();
    final seen = asList(Store.ls('passSeen:${d.id}')).map(toS).toSet();
    if (ids.every(seen.contains)) return;
    Store.lsSet('passSeen:${d.id}', {...seen, ...ids}.toList());
    f(d);
  }

  // ---- local storage of trips (per Google account; "guest" when not signed in) ----
  void loadTrips() {
    tr = {};
    for (final v in Store.all('trips')) {
      final t = Trip.fromJson(v);
      if (t.uid == uid) tr[t.id] = t;
    }
    AC.invalidate();
  }

  @override
  Future<void> storeTrip(Trip t) async {
    if (t.draft) return;
    t.uid = uid;
    tr[t.id] = t;
    await Store.put('trips', '$uid:${t.id}', t.toJson());
  }

  @override
  void saveTrip(Trip t) {
    if (t.draft) return;
    t.updated = nowMs();
    t.rev++;
    storeTrip(t);
    schedSync();
    notifyListeners();
  }

  Iterable<Trip> live() => tr.values.where((t) => !t.deleted && t.kind.isEmpty);

  List<dynamic> myPlaces() {
    final r = tr['__myplaces'];
    return r != null && !r.deleted ? r.list : const [];
  }

  void saveMyPlaces(List<dynamic> l) {
    storeTrip(Trip()
      ..id = '__myplaces'
      ..kind = 'myplaces'
      ..list = l
      ..rev = (tr['__myplaces']?.rev ?? 0) + 1
      ..updated = nowMs());
    schedSync();
    notifyListeners();
  }

  void delPrivate(Map<String, dynamic> p) {
    saveMyPlaces(myPlaces().where((x) => asMap(x)['id'] != p['id']).toList());
  }

  void delTrip(Trip t) {
    final keep = t.copy();
    storeTrip(Trip()
      ..id = t.id
      ..deleted = true
      ..rev = t.rev + 1
      ..updated = nowMs());
    schedSync();
    if (dest != null && dest!.id == t.id) unloadMap();
    notifyListeners();
    toast('Trip deleted', btn: 'Undo', ms: 7000, fn: () {
      keep.updated = nowMs();
      keep.rev = (tr[keep.id]?.rev ?? keep.rev) + 1;
      storeTrip(keep);
      schedSync();
      notifyListeners();
    });
  }

  Trip mkTrip(Trip d, {String? dFrom, String? dTo, bool quick = false, Map<String, int>? sel, bool useSel = false, bool draft = false}) {
    final t = d.copy()
      ..id = newId()
      ..created = nowMs()
      ..status = 'planned'
      ..viewed = {}
      ..booked = []
      ..dFrom = dFrom ?? today()
      ..dTo = dTo ?? dFrom ?? today()
      ..quick = quick
      ..sel = useSel ? sel : d.sel
      ..uid = ''
      ..completedAt = null
      ..stats = null
      ..draft = draft;
    final cur = dest;
    if (quick &&
        cur != null &&
        cur.quick &&
        tr[cur.id] != null &&
        !tr[cur.id]!.deleted &&
        cur.status != 'done' &&
        cur.viewed.isEmpty) {
      t.id = cur.id;
      t.created = cur.created;
    }
    return t;
  }

  void openTrip(Trip t, {bool stay = false}) {
    qCtrl.text = t.q.isNotEmpty ? t.q : t.name;
    q0Ctrl.text = t.from?.name ?? '';
    load(t);
    if (!t.draft) Store.lsSet('cur:$uid', t.id);
    if (!stay) go('map');
    sheet('half');
    barMinReq.value = true;
    ensureRoute(t);
  }

  /// A trip opened again: its road is looked up again when it is missing or more than a day old (roads are
  /// opened, closed and changed; the routing data is updated about daily). The road the user picked is kept
  /// when it is still among the routes. Not while navigating.
  void ensureRoute(Trip t) {
    if (t.from == null || !Net.online || trk.on) return;
    if (hav(t.from!.lat, t.from!.lng, t.lat, t.lng) < 3) return;
    final old = t.route;
    // a road from the other map source (OpenStreetMap ↔ TomTom) is looked up again: it would not lie on the roads drawn
    final sameSrc = old == null || (old.src == 'tomtom') == Net.ttTiles();
    if (old != null && old.pts.isNotEmpty && sameSrc && nowMs() - old.t < 86400000) return;
    roads.routes(t.from!, Pt(t.name, t.lat, t.lng), t.stops).then((l) {
      if (l.isEmpty || trk.on) return;
      var k = 0;
      if (old != null && old.alts.isNotEmpty && old.sel < old.alts.length) {
        final was = old.alts[old.sel];
        final i = l.indexWhere((x) => x.via == was.via && (x.km - was.km).abs() < math.max(2, was.km * .05));
        if (i >= 0) k = i;
      }
      t.route = TripRoute.make(l, k);
      storeTrip(t);
      if (dest == t) {
        route = t.route;
        routeChanged();
      }
    }).catchError((_) {});
  }

  void openSaved(Trip d) {
    final ts = live().where((x) => x.name == d.name && x.status != 'done').toList()
      ..sort((a, b) => b.updated.compareTo(a.updated));
    Trip t;
    if (ts.isEmpty) {
      t = mkTrip(d, draft: true);
    } else {
      t = ts.first;
      if ((t.route == null || t.route!.pts.isEmpty) && d.route != null) {
        t.route = d.route;
        storeTrip(t);
      }
      if (t.det.isEmpty) t.det = d.det;
    }
    openTrip(t, stay: true);
  }

  void unloadMap({bool keepCur = false}) {
    dest = null;
    places = [];
    route = null;
    start = null;
    order = [];
    tour = null;
    tourSig = '';
    viewed = {};
    legs = [];
    selected = -1;
    if (!keepCur) Store.lsSet('cur:$uid', null);
    closeDetail();
    say('Plan a trip in the Trip tab, or search a destination above.');
  }

  /// Save a search result (draft) to "Your trips".
  void saveDraft(Trip t, String nm, String f, String to) {
    t.draft = false;
    t.quick = false;
    final auto = '${t.from != null && t.from!.name.isNotEmpty ? '${t.from!.name} → ' : ''}${t.name}';
    t.title = nm.isNotEmpty && nm != auto ? nm : null;
    t.dFrom = f;
    t.dTo = to;
    t.viewed = viewed;
    saveTrip(t);
    Store.lsSet('cur:$uid', t.id);
    render();
  }

  KmMin? tripStats(Trip t) {
    if (dest != t || tour == null) return t.stats;
    double km = 0, mn = 0;
    for (final l in tour!.legs) {
      km += l.km;
      mn += l.min;
    }
    return KmMin(km, mn);
  }

  void finishTrip(Trip t) {
    t.stats = tripStats(t);
    t.status = 'done';
    t.completedAt = nowMs();
    t.auto = false;
    saveTrip(t);
    toast('Trip finished — saved to History', btn: 'Undo', ms: 7000, fn: () {
      t.status = 'planned';
      t.completedAt = null;
      saveTrip(t);
    });
  }

  void reopenTrip(Trip t) {
    t.status = 'planned';
    t.completedAt = null;
    t.auto = false;
    saveTrip(t);
    toast('Trip reopened');
  }

  /// trips whose "to" date has passed: finished automatically if at least one place was visited
  void autoClose() {
    final d = today();
    for (final t in live().toList()) {
      if (t.status == 'done' || t.dTo.isEmpty || t.dTo.compareTo(d) >= 0) continue;
      if (t.visitedList.isNotEmpty) {
        t.status = 'done';
        final e = parseYmd(t.dTo)!;
        t.completedAt = DateTime(e.year, e.month, e.day, 23, 59).millisecondsSinceEpoch;
        t.auto = true;
        saveTrip(t);
      } else if (t.quick) {
        storeTrip(Trip()
          ..id = t.id
          ..deleted = true
          ..rev = t.rev + 1
          ..updated = nowMs());
      }
    }
  }

  void go(String t) {
    // the keyboard and the search suggestions of the tab being left must not stay over the new tab
    if (t != curTab) FocusManager.instance.primaryFocus?.unfocus();
    curTab = t;
    if (t != 'map') sugPage = false;
    Store.lsSet('tab', t);
    notifyListeners();
  }

  bool sugPage = false;

  // ---- account ----
  Future<void> enterApp({bool adopt = false}) async {
    loginShown = false;
    final s = Auth.sess;
    // came here from the 🎬 button: keep the trip on the map (the video screen opens with it after signing in)
    final keepMap = pendVideo;
    if (s == null || s.guest) pendVideo = false;
    uid = s == null || s.guest ? 'guest' : s.uid;
    syFid = null;
    if (adopt && s != null && !s.guest) await adoptGuest();
    loadTrips();
    autoClose();
    final c = toS(Store.ls('cur:$uid'));
    final t = tr[c];
    if (t != null && !t.deleted && !keepMap) {
      if (dest == null || dest!.id != t.id) openTrip(t, stay: true);
    } else if (dest != null && !keepMap) {
      unloadMap();
    }
    curTab = keepMap ? 'map' : (Store.ls('tab')?.toString() ?? 'map');
    if (curTab == 'admin' && !(Auth.sess?.admin ?? false)) curTab = 'map';
    notifyListeners();
    // the location request was held back while the sign-in page was showing
    Future.delayed(const Duration(milliseconds: 300), () {
      if (!regionDone) initRegion();
    });
    if (s != null && !s.guest) {
      if (!Auth.tokValid()) await Auth.refreshSilently();
      if (Auth.tokValid()) {
        sync();
        Auth.whoami().then((_) => notifyListeners());
        flushQueue();
        flushSup();
        loadMine();
        loadMineSup();
      } else {
        syncTxt(Net.online ? 'Tap ⟳ to back up' : 'Offline — will back up when online');
      }
    }
  }

  Future<void> adoptGuest() async {
    final u = Auth.sess!.uid;
    for (final v in Store.all('trips')) {
      final t = Trip.fromJson(v);
      if (t.uid != 'guest') continue;
      t.uid = u;
      t.updated = nowMs();
      await Store.put('trips', '$u:${t.id}', t.toJson());
      await Store.del('trips', 'guest:${t.id}');
    }
    final c = Store.ls('cur:guest');
    if (c != null && Store.ls('cur:$u') == null) Store.lsSet('cur:$u', c);
    Store.lsSet('cur:guest', null);
  }

  Future<void> signOutApp() async {
    if (trk.on) stopTrk();
    unloadMap(keepCur: true);
    await Auth.signOut();
    tr = {};
    uid = 'guest';
    syTxt = '';
    syFid = null;
    loginShown = true;
    notifyListeners();
  }

  // ---- backup to the user's own Google Drive (hidden app folder) ----
  void syncTxt(String t) {
    syTxt = t;
    notifyListeners();
  }

  void schedSync() {
    if (!Auth.signedIn) return;
    syTimer?.cancel();
    syTimer = Timer(const Duration(milliseconds: 2500), sync);
  }

  List<String> mergeRemote(List<dynamic> r) {
    final ch = <String>[];
    for (final rv in r) {
      final rm = asMap(rv);
      if (toS(rm['id']).isEmpty) continue;
      final l = tr[toS(rm['id'])];
      if (l != null && (l.rev > toI(rm['rev']) || (l.rev == toI(rm['rev']) && l.updated >= toI(rm['updated'])))) continue;
      final m = Trip.fromJson(rm);
      if (l != null && !l.deleted && !m.deleted) {
        if (l.det.isNotEmpty) m.det = l.det;
        if (l.route != null && l.route!.pts.isNotEmpty && (m.route == null || m.route!.pts.isEmpty)) m.route = l.route;
        // the backup keeps a thinned GPS track and no return-road points: keep the full ones from this phone
        if (l.track.length > m.track.length) m.track = l.track;
        if (l.ret != null && l.ret!['pts'] != null && m.ret != null && m.ret!['pts'] == null && toS(jsonEncode(l.ret!['via'])) == toS(jsonEncode(m.ret!['via']))) {
          m.ret!['pts'] = l.ret!['pts'];
        }
      }
      storeTrip(m);
      ch.add(m.id);
    }
    return ch;
  }

  void afterMerge(List<String> ch) {
    if (ch.isEmpty) return;
    AC.invalidate();
    if (dest != null && ch.contains(dest!.id)) {
      final t = tr[dest!.id]!;
      if (t.deleted) {
        unloadMap();
      } else if (!detailOpen) {
        load(t);
      }
    } else if (dest == null) {
      final c = toS(Store.ls('cur:$uid'));
      if (tr[c] != null && !tr[c]!.deleted) openTrip(tr[c]!, stay: true);
    }
    notifyListeners();
  }

  Future<void> sync() async {
    final s = Auth.sess;
    if (s == null || s.guest) return;
    if (!s.drive) {
      syncTxt('Backup is off — sign out and in again and allow Google Drive access');
      return;
    }
    if (!Net.online) {
      syncTxt('Offline — will back up when online');
      return;
    }
    if (!Auth.tokValid()) {
      if (!await Auth.refreshSilently()) {
        syncTxt('Tap ⟳ to back up');
        return;
      }
    }
    if (syBusy) {
      syAgain = true;
      return;
    }
    syBusy = true;
    syncTxt('Backing up…');
    final u = uid;
    const d = 'https://www.googleapis.com/drive/v3/files', up = 'https://www.googleapis.com/upload/drive/v3/files';
    try {
      var id = syFid;
      if (id == null) {
        final r = await Auth.gf('$d?spaces=appDataFolder&fields=files(id)&q=${Uri.encodeComponent("name='tour-guide-data.json'")}');
        final fs = asList(asMap(jsonDecode(r.body))['files']);
        id = fs.isNotEmpty ? toS(asMap(fs.first)['id']) : null;
      }
      syFid = id;
      // Another phone may write the backup between our read and our write. The write only goes through when the
      // file is still the one we read (If-Match with its ETag); otherwise Drive answers 412 and we read, merge and
      // try again (up to 3 times).
      final ch = <String>[];
      String body = '';
      for (var attempt = 0;; attempt++) {
        Map<String, dynamic>? remote;
        String etag = '';
        if (id != null) {
          final r = await Auth.gf('$d/$id?alt=media');
          etag = r.headers['etag'] ?? '';
          remote = asMap(jsonDecode(utf8.decode(r.bodyBytes)));
        }
        if (u != uid) throw 'switched';
        ch.addAll(mergeRemote(asList(remote?['trips'])));
        body = jsonEncode({
          'app': 'tour-guide',
          'v': 2,
          'updated': nowMs(),
          'trips': tr.values.map((t) => t.toJson(slim: true)).toList()
        });
        if (syFid == null) break;
        try {
          await Auth.gf('$up/$syFid?uploadType=media',
              method: 'PATCH', headers: {'Content-Type': 'application/json', if (etag.isNotEmpty) 'If-Match': etag}, body: body);
          break;
        } catch (e) {
          if (e != 'conflict' || attempt >= 2) rethrow;
        }
      }
      if (syFid == null) { // first backup: create the file
        final b = 'tg${nowMs()}';
        final r = await Auth.gf('$up?uploadType=multipart&fields=id',
            method: 'POST',
            headers: {'Content-Type': 'multipart/related; boundary=$b'},
            body: '--$b\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n'
                '${jsonEncode({'name': 'tour-guide-data.json', 'parents': ['appDataFolder']})}\r\n'
                '--$b\r\nContent-Type: application/json\r\n\r\n$body\r\n--$b--');
        syFid = toS(asMap(jsonDecode(r.body))['id']);
      }
      syT = nowMs();
      syncTxt('Backed up ${hm(DateTime.now())}');
      afterMerge(ch);
    } catch (e) {
      if (e == 'switched') {
      } else if (e == 'auth') {
        syncTxt('Tap ⟳ to back up');
      } else if (e == 'noscope') {
        Auth.sess?.drive = false;
        Auth.save();
        syncTxt('Backup is off — sign out and in again and allow Google Drive access');
      } else {
        if (e == 'gone') syFid = null;
        syncTxt('Backup failed — will retry');
        Timer(const Duration(seconds: 30), schedSync);
      }
    } finally {
      syBusy = false;
      if (syAgain) {
        syAgain = false;
        schedSync();
      }
    }
  }

  /// "⟳" in the profile card.
  Future<void> backupNow() async {
    try {
      await Auth.withTok();
      await sync();
      Auth.whoami().then((_) => notifyListeners());
      flushQueue();
      flushSup();
    } catch (e) {
      syncTxt('Not backed up — tap ⟳ to retry');
    }
  }

  // ---- suggestions sent to the admin (with photos/videos) ----
  Future<String> sendReq(Map<String, dynamic> item, [void Function(String)? prog]) async {
    final j = await Backend.api('submit', {'req': item['req']});
    final id = toS(j['id']);
    final files = asList(item['files']);
    for (var i = 0; i < files.length; i++) {
      final f = asMap(files[i]);
      prog?.call('Uploading ${toS(f['type']).startsWith('video') ? 'video' : 'photo'} ${i + 1} of ${files.length}…');
      final Uint8List? bytes =
          toS(f['blob']).isNotEmpty ? await Store.readBlob(toS(f['blob'])) : base64Decode(toS(f['data']));
      if (bytes == null || bytes.isEmpty) continue; // the file is gone: send the rest
      await Backend.upload(id, toS(f['name']), toS(f['type']), bytes);
    }
    await Backend.api('finish', {'id': id});
    for (final f in files) {
      final b = toS(asMap(f)['blob']);
      if (b.isNotEmpty) await Store.delBlob(b);
    }
    return id;
  }

  Future<void> flushQueue() async {
    if (qBusy || !Auth.signedIn || !Net.online || !Backend.on || !Auth.tokValid()) return;
    qBusy = true;
    var n = 0;
    try {
      for (final k in Store.keys('q')) {
        final it = asMap(Store.get('q', k));
        if (toS(it['uid']) != uid) continue;
        await sendReq(it);
        await Store.del('q', k);
        n++;
      }
    } catch (_) {}
    qBusy = false;
    if (n > 0) {
      toast('$n saved suggestion${n > 1 ? 's were' : ' was'} sent for review');
      loadMine();
    }
  }

  List<Map<String, dynamic>> queued() =>
      Store.all('q').map(asMap).where((x) => toS(x['uid']) == uid).toList();

  List<Map<String, dynamic>> mine() => asList(Store.ls('mine:$uid')).map(asMap).toList();

  Future<void> loadMine() async {
    if (!Auth.signedIn || !Backend.on || !Net.online || !Auth.tokValid()) return;
    try {
      final j = await Backend.api('mine');
      Store.lsSet('mine:$uid', j['requests']);
      notifyListeners();
    } catch (_) {}
  }

  // ---- support messages ----
  List<Map<String, dynamic>> supQ() => asList(Store.ls('supQ')).map(asMap).toList();

  void supQueue(Map<String, dynamic> item) {
    final q = supQ()..add({'item': item, 'at': nowMs()});
    Store.lsSet('supQ', q);
    notifyListeners();
  }

  Future<void> flushSup() async {
    final q = supQ();
    if (supBusy || q.isEmpty || !Auth.signedIn || !Net.online || !Backend.on || !Auth.tokValid()) return;
    supBusy = true;
    final it = q.first;
    try {
      await Backend.api('support', {'item': it['item']}, 60);
      Store.lsSet('supQ', supQ().where((x) => x['at'] != it['at']).toList());
      supBusy = false;
      toast('Your saved support message was sent');
      notifyListeners();
      await flushSup();
      loadMineSup();
    } catch (_) {
      supBusy = false;
    }
  }

  Future<void> loadMineSup() async {
    if (!Auth.signedIn || !Net.online || !Backend.on || !Auth.tokValid()) return;
    try {
      final j = await Backend.api('mySupport');
      supMine = asList(j['items']).map(asMap).toList();
      notifyListeners();
    } catch (_) {
      supMine ??= [];
    }
  }

  bool helpDot() {
    final seen = toI(Store.ls('supSeen'));
    return (supMine ?? []).any((r) => toS(r['reply']).isNotEmpty && _ms(r['repliedAt']) > seen);
  }

  static int _ms(dynamic v) {
    if (v is num) return v.toInt();
    final d = DateTime.tryParse(toS(v));
    return d?.millisecondsSinceEpoch ?? 0;
  }
}
