import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';
import 'net.dart';
import 'routing.dart';

/// A friend in a group, with their last shared location.
class Friend {
  final String email, name;
  final double lat, lng, acc;
  final double? h, spd;
  final int at; // when the location was shared (ms), 0 = never
  final bool me;
  Friend(this.email, this.name, this.lat, this.lng, this.acc, this.h, this.spd, this.at, this.me);

  bool get hasPos => at > 0 && isFin(lat) && isFin(lng);

  /// Sharing right now (location sent in the last 10 minutes).
  bool get active => hasPos && nowMs() - at < 10 * 60000;
  LL get ll => LL(lat, lng);
  String get short => (name.isNotEmpty ? name : email.split('@').first).split(' ').first;

  static Friend fromJson(dynamic v, String myEmail) {
    final j = asMap(v);
    final e = toS(j['email']).toLowerCase();
    return Friend(e, toS(j['name']), j['lat'] == null ? double.nan : toD(j['lat']), j['lng'] == null ? double.nan : toD(j['lng']),
        toD(j['acc']), j['h'] == null ? null : toD(j['h']), j['spd'] == null ? null : toD(j['spd']), toI(j['at']), e == myEmail);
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
/// "Share my location" is on and the app is open; the map shows the members who are sharing right now.
class Friends extends ChangeNotifier {
  static final i = Friends._();
  Friends._();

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

  /// Members sharing their location now (not you).
  List<Friend> get activeOthers => members.where((m) => !m.me && m.active).toList();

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
    notifyListeners();
    pull();
  }

  /// Latest locations of the current group.
  Future<void> pull() async {
    if (cur.isEmpty || !Auth.signedIn || !Net.online) return;
    try {
      final j = await Backend.api('fgLocs', {'code': cur});
      members = asList(j['members']).map((m) => Friend.fromJson(m, _me)).toList()
        ..sort((a, b) => a.me ? -1 : (b.me ? 1 : (b.active ? 1 : 0) - (a.active ? 1 : 0)));
      lastPull = nowMs();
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
    } catch (_) {}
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

  /// Share my location with my groups (every 30 s while the app is open).
  Future<void> setSharing(bool v, {Future<bool> Function()? askLocation}) async {
    if (v && askLocation != null && !await askLocation()) return;
    sharing = v;
    Store.lsSet('fshare', v ? 1 : null);
    _push?.cancel();
    _push = null;
    notifyListeners();
    if (v) {
      await _send();
      _push = Timer.periodic(const Duration(seconds: 30), (_) => _send());
    } else {
      try {
        await Backend.api('fgPut', {'on': false}); // stop showing me to my friends
      } catch (_) {}
      pull();
    }
  }

  /// Called by the app with each GPS fix while tracking, so the shared position is fresh.
  void gps(double a, double o, [Position? p]) {
    myLat = a;
    myLng = o;
    if (p != null) _fix = p;
  }

  /// The tracking GPS fix (when tracking / navigating): sharing reuses it instead of starting the GPS again.
  Position? _fix;

  Future<void> _send() async {
    if (!sharing || !Auth.signedIn || !Net.online) return;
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
      await Backend.api('fgPut', {
        'on': true,
        'lat': p.latitude,
        'lng': p.longitude,
        'acc': p.accuracy,
        if (!p.heading.isNaN && p.speed > .7) 'h': p.heading,
        'spd': p.speed.isNaN ? 0 : p.speed,
      });
      if (show) pull();
    } catch (_) {}
  }

  /// Start sharing again after the app restarts (when it was left on).
  void resume() {
    if (sharing && Auth.signedIn && _push == null) {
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
