import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';
import 'bg_location.dart';
import 'net.dart';
import 'routing.dart';

/// A friend in a group, with their last shared location.
class Friend {
  final String email, name;
  final double lat, lng, acc;
  final double? h, spd;
  final int at; // when the location was shared (ms), 0 = never
  final bool me;

  /// The road they took in the last hours (also the part sent late, after a stretch without signal).
  final List<LL> trail;
  Friend(this.email, this.name, this.lat, this.lng, this.acc, this.h, this.spd, this.at, this.me, [this.trail = const []]);

  /// No update for over 3 minutes while sharing: most likely no signal where they are (hills, forest, tunnel).
  bool get quiet => hasPos && nowMs() - at > 3 * 60000;

  /// Minutes since their last update.
  int get mins => ((nowMs() - at) / 60000).floor();

  /// Was moving at their last update (km/h; 0 when standing).
  double get kmh => (spd ?? 0) > 1.4 ? spd! * 3.6 : 0;

  /// About how far they can be from their last spot by now (km), from their speed then — capped, roads in the
  /// hills are slow. Null when they were not moving or the update is recent.
  double? get reachKm {
    if (!quiet || kmh <= 0) return null;
    final h = math.min(mins, 120) / 60;
    return math.min(kmh, 45) * h;
  }

  Map<String, dynamic> toJson() => {
        'email': email,
        'name': name,
        if (hasPos) ...{'lat': lat, 'lng': lng, 'acc': acc, 'h': h, 'spd': spd, 'at': at},
        if (trail.isNotEmpty) 'trail': [for (final p in trail) [p.a, p.o]],
      };

  bool get hasPos => at > 0 && isFin(lat) && isFin(lng);

  /// Sharing right now (location sent in the last 10 minutes).
  bool get active => hasPos && nowMs() - at < 10 * 60000;
  LL get ll => LL(lat, lng);
  String get short => (name.isNotEmpty ? name : email.split('@').first).split(' ').first;

  static Friend fromJson(dynamic v, String myEmail) {
    final j = asMap(v);
    final e = toS(j['email']).toLowerCase();
    final tr = <LL>[
      for (final p in asList(j['trail']))
        if (p is List && p.length >= 2) LL(toD(p[0]), toD(p[1]))
    ];
    return Friend(e, toS(j['name']), j['lat'] == null ? double.nan : toD(j['lat']), j['lng'] == null ? double.nan : toD(j['lng']),
        toD(j['acc']), j['h'] == null ? null : toD(j['h']), j['spd'] == null ? null : toD(j['spd']), toI(j['at']), e == myEmail, tr);
  }
}

class FGroup {
  final String code, name;
  final int n;
  final bool owner;
  FGroup(this.code, this.name, this.n, this.owner);
  static FGroup fromJson(dynamic v) {
    final j = asMap(v);
    return FGroup(toS(j['code']), toS(j['name']), toI(j['n']), j['owner'] == true);
  }
}

/// Friends' locations: groups of up to 10 people joined with a group ID. Your location is shared only while
/// "Share my location" is on; the map shows the members who are sharing.
///
/// Without signal (hill stations, forests): nobody's phone can reach the server, so
///  - your own GPS points are kept on the phone and sent together as soon as there is any network (even a
///    few seconds of 2G), so your friends see the road you took, not just a jump;
///  - your friends stay on the map where they were last seen, with the time, the road they took and how far
///    they could have gone since (from their speed then) — read from the phone when the app opens offline;
///  - sharing keeps running with the screen off (a notification shows it), so points are collected all the way.
class Friends extends ChangeNotifier {
  static final i = Friends._();
  Friends._() {
    // the network is back: send the points kept while offline, and fetch everyone's latest
    Net.onlineChanges.addListener(() {
      if (!Net.online) return;
      if (sharing && _q.isNotEmpty) _send();
      if (show || _watchers > 0) pull();
    });
  }

  static const maxMembers = 10;

  List<FGroup> groups = [];
  String cur = Store.ls('fgrp')?.toString() ?? '';
  List<Friend> members = [];
  bool sharing = Store.ls('fshare') == 1;
  bool show = false; // friends drawn on the map (the 👥 button)
  bool busy = false;
  int lastPull = 0;

  /// Road from you to the friend whose details are open.
  Friend? routeTo;
  Leg? route;

  Timer? _poll, _push;
  double? myLat, myLng;

  /// Run after each refresh of the group (the group trip uses the same 15-second update).
  final List<VoidCallback> pullHooks = [];

  String get _me => Auth.sess?.email.toLowerCase() ?? '';
  FGroup? get group {
    for (final g in groups) {
      if (g.code == cur) return g;
    }
    return null;
  }

  /// Members sharing their location (not you): now, or last seen in the last 12 hours (no signal).
  List<Friend> get activeOthers => members.where((m) => !m.me && m.hasPos && m.mins < 12 * 60).toList();

  void _set(String c) {
    cur = c;
    Store.lsSet('fgrp', c.isEmpty ? null : c);
  }

  Future<void> loadGroups() async {
    if (!Auth.signedIn) return;
    final j = await Backend.api('fgList');
    groups = asList(j['groups']).map(FGroup.fromJson).toList();
    if (group == null) _set(groups.isNotEmpty ? groups.first.code : '');
    notifyListeners();
  }

  Future<String> create(String name) async {
    final j = await Backend.api('fgCreate', {'name': name.trim(), 'me': Auth.sess?.name ?? ''});
    final code = toS(j['code']);
    _set(code);
    await loadGroups();
    await pull();
    return code;
  }

  Future<void> join(String code) async {
    final c = code.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    await Backend.api('fgJoin', {'code': c, 'me': Auth.sess?.name ?? ''});
    _set(c);
    await loadGroups();
    await pull();
  }

  Future<void> leave(String code) async {
    await Backend.api('fgLeave', {'code': code});
    if (cur == code) {
      _set('');
      members = [];
      clearRoute();
    }
    await loadGroups();
  }

  void select(String code) {
    _set(code);
    members = [];
    clearRoute();
    _loadCache();
    notifyListeners();
    pull();
  }

  /// Last answer for the group, kept on the phone: friends' last-seen places when the app opens without signal.
  void _loadCache() {
    if (members.isNotEmpty || cur.isEmpty) return;
    final c = Store.ls('fmem:$cur');
    if (c is! Map) return;
    members = asList(c['m']).map((m) => Friend.fromJson(m, _me)).toList();
    lastPull = toI(c['t']);
    if (members.isNotEmpty) notifyListeners();
  }

  /// Latest locations of the current group.
  Future<void> pull() async {
    if (cur.isEmpty || !Auth.signedIn) return;
    if (!Net.online) {
      _loadCache();
      return;
    }
    try {
      final j = await Backend.api('fgLocs', {'code': cur});
      members = asList(j['members']).map((m) => Friend.fromJson(m, _me)).toList()
        ..sort((a, b) => a.me ? -1 : (b.me ? 1 : (b.active ? 1 : 0) - (a.active ? 1 : 0)));
      lastPull = nowMs();
      Store.lsSet('fmem:$cur', {'t': lastPull, 'm': [for (final m in members) m.toJson()]});
      for (final f in [...pullHooks]) {
        f();
      }
      // keep the road to the friend you're looking at up to date
      final rt = routeTo;
      if (rt != null) {
        for (final m in members) {
          if (m.email == rt.email) routeTo = m;
        }
      }
      notifyListeners();
    } catch (_) {
      _loadCache(); // no signal (the phone says "connected" but nothing gets through)
    }
  }

  /// 👥 on the map: show / hide friends (refreshed every 15 s while shown).
  void setShow(bool v) {
    show = v;
    if (!v && _watchers == 0) clearRoute();
    _syncPoll();
    notifyListeners();
  }

  /// Screens that show friends without the 👥 page (the trip card's avatars) — friends refresh while any is open.
  int _watchers = 0;
  bool get watching => _watchers > 0 && cur.isNotEmpty && Auth.signedIn;
  void watch(bool on) {
    _watchers = math.max(0, _watchers + (on ? 1 : -1));
    _syncPoll();
  }

  void _syncPoll() {
    final want = (show || _watchers > 0) && cur.isNotEmpty && Auth.signedIn;
    if (want && _poll == null) {
      pull();
      // every 45 s (friends share every 30 s; faster polling only cost battery and server time)
      _poll = Timer.periodic(const Duration(seconds: 45), (_) => pull());
    } else if (!want && _poll != null) {
      _poll!.cancel();
      _poll = null;
    }
  }

  /// Share my location with my groups (every 30 s; with the screen off too, see [bgOn]).
  Future<void> setSharing(bool v, {Future<bool> Function()? askLocation}) async {
    if (v && askLocation != null && !await askLocation()) return;
    sharing = v;
    Store.lsSet('fshare', v ? 1 : null);
    _push?.cancel();
    _push = null;
    notifyListeners();
    if (v) {
      _syncOwn();
      await _send();
      _push = Timer.periodic(const Duration(seconds: 30), (_) => _send());
    } else {
      _syncOwn();
      _q.clear();
      Store.lsSet('fq', null);
      try {
        await Backend.api('fgPut', {'on': false}); // stop showing me to my friends
      } catch (_) {}
      pull();
    }
  }

  /// Keep sharing with the screen off / another app open (on by default; a notification shows it on Android).
  bool get bgOn => Store.ls('fbg') != 'off';
  set bgOn(bool v) {
    Store.lsSet('fbg', v ? null : 'off');
    _syncOwn(restart: true);
    notifyListeners();
  }

  /// Called by the app with each GPS fix while tracking, so the shared position is fresh.
  void gps(double a, double o, [Position? p]) {
    myLat = a;
    myLng = o;
    if (p != null) _fix = p;
  }

  /// The tracking GPS fix (when tracking / navigating): sharing reuses it instead of starting the GPS again.
  Position? _fix;

  // ---- sharing's own GPS (when the app is not tracking / navigating) ----
  StreamSubscription<Position>? _own;
  bool _tracking = false;

  /// The app's tracking / navigation started or stopped. Only one GPS stream may run at a time (the plugin
  /// shares one stream), so sharing stops its own while tracking runs and uses the tracking fixes ([gps]).
  void tracking(bool on) {
    _tracking = on;
    _syncOwn();
  }

  void _syncOwn({bool restart = false}) {
    final want = sharing && Auth.signedIn && !_tracking && !kIsWeb;
    if (restart || !want) {
      _own?.cancel();
      _own = null;
    }
    if (want && _own == null) {
      try {
        _own = Geolocator.getPositionStream(locationSettings: BgLocation.shareSettings(background: bgOn))
            .listen((p) => gps(p.latitude, p.longitude, p), onError: (_) {});
      } catch (_) {}
    }
  }

  // ---- points kept while there is no signal ----
  /// GPS points not sent yet (oldest first): {lat, lng, t, acc}. Kept on the phone, sent with the next update.
  final List<Map<String, dynamic>> _q = [
    for (final x in asList(Store.ls('fq')))
      if (x is Map) Map<String, dynamic>.from(x)
  ];

  /// How many of your points are waiting for the network.
  int get waiting => _q.length;

  void _keep(Position p) {
    final t = p.timestamp.millisecondsSinceEpoch;
    if (_q.isNotEmpty) {
      final l = _q.last;
      final dt = t - toI(l['t']);
      final dm = hav(toD(l['lat']), toD(l['lng']), p.latitude, p.longitude) * 1000;
      // a point every 30 m driven (or every 5 minutes standing): enough for the road, light to send
      if (dt < 20000 || (dm < 30 && dt < 5 * 60000)) return;
    }
    _q.add({'lat': p.latitude, 'lng': p.longitude, 't': t, 'acc': p.accuracy.isFinite ? p.accuracy.round() : null});
    // 12 hours at most, and at most 300 points (every other one of the oldest half goes when full)
    _q.removeWhere((x) => toI(x['t']) < nowMs() - 12 * 3600000);
    if (_q.length > 300) {
      final half = _q.length ~/ 2;
      final old = [for (var k = 0; k < half; k++) if (k.isEven) _q[k]];
      _q.replaceRange(0, half, old);
    }
    Store.lsSet('fq', _q);
  }

  bool _sending = false;

  Future<void> _send() async {
    if (!sharing || !Auth.signedIn || _sending) return;
    _sending = true;
    try {
      final f = _fix;
      Position? p = f != null && DateTime.now().difference(f.timestamp).inSeconds < 60 ? f : null;
      if (p == null) {
        try {
          p = await Geolocator.getCurrentPosition(
              locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 12)));
        } catch (_) {
          p = await Geolocator.getLastKnownPosition();
        }
      }
      if (p == null) return;
      myLat = p.latitude;
      myLng = p.longitude;
      if (!Net.online) {
        // no network at all: keep the point for later (GPS works without signal)
        _keep(p);
        notifyListeners();
        return;
      }
      final batch = List.of(_q);
      try {
        await Backend.api(
            'fgPut',
            {
              'on': true,
              'lat': p.latitude,
              'lng': p.longitude,
              'acc': p.accuracy,
              't': p.timestamp.millisecondsSinceEpoch,
              if (!p.heading.isNaN && p.speed > .7) 'h': p.heading,
              'spd': p.speed.isNaN ? 0 : p.speed,
              if (batch.isNotEmpty) 'pts': batch,
            },
            // weak signal: a short wait, and the points are kept for the next try instead
            batch.isNotEmpty ? 25 : 12);
        _q.removeRange(0, math.min(batch.length, _q.length));
        Store.lsSet('fq', _q.isEmpty ? null : _q);
      } catch (_) {
        _keep(p); // "connected" but nothing gets through (one bar, no data): keep it
      }
      notifyListeners();
      if (show) pull();
    } catch (_) {
    } finally {
      _sending = false;
    }
  }

  /// Start sharing again after the app restarts (when it was left on).
  void resume() {
    if (sharing && Auth.signedIn && _push == null) {
      _syncOwn();
      _send();
      _push = Timer.periodic(const Duration(seconds: 30), (_) => _send());
    }
  }

  /// Straight-line km from you to [f] (null when your location isn't known yet).
  double? kmTo(Friend f) {
    if (myLat == null || myLng == null || !f.hasPos) return null;
    return hav(myLat!, myLng!, f.lat, f.lng);
  }

  /// Road route from you to [f] (shown on the map when you open the friend's details).
  Future<void> routeFor(Friend f, LL me) async {
    routeTo = f;
    route = null;
    notifyListeners();
    try {
      final l = await Routing.routeLegs('car', [me, f.ll], nocache: true);
      if (routeTo?.email == f.email && l.isNotEmpty && l.first != null) route = l.first;
    } catch (_) {}
    notifyListeners();
  }

  void clearRoute() {
    routeTo = null;
    route = null;
    notifyListeners();
  }
}
