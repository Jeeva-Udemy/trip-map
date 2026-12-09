import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../core/store.dart';
import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';
import 'net.dart';

/// Where you are right now, for the live link: position, heading, speed (m/s) and minutes left (null = not navigating).
typedef LiveFix = ({double lat, double lng, double? h, double spd, double? eta});

/// SOS / "share live trip": a link anyone can open (no app, no sign-in) that shows where you are and your ETA,
/// refreshed every 30 s, until the trip ends or you stop it. Usually sent by WhatsApp for safety.
class LiveShare extends ChangeNotifier {
  static final i = LiveShare._();
  LiveShare._();

  String token = Store.ls('lsTok')?.toString() ?? '';
  int until = toI(Store.ls('lsUntil'));
  String dest = Store.ls('lsDest')?.toString() ?? '';
  Timer? _t;
  int lastSent = 0;

  /// Set by the app: your position while tracking / navigating (null = ask the GPS).
  LiveFix? Function()? source;

  bool get on => token.isNotEmpty && nowMs() < until;

  String get url => '${Backend.burl().replaceAll(RegExp(r'/+$'), '')}/live/$token';

  /// The message to send: "Follow my trip to Ooty live: <link>".
  String message(String name) =>
      '📍 ${name.isNotEmpty ? '$name is' : "I'm"} sharing a live trip${dest.isNotEmpty ? ' to $dest' : ''} with you. '
      'Follow it here (no app needed): $url';

  /// Start a live link for [hours] (until the end of the trip). Returns the link.
  Future<String> start({String destName = '', double? dlat, double? dlng, int hours = 24}) async {
    if (!Auth.signedIn) throw 'Sign in with Google to share your live trip.';
    if (!Net.online) throw 'Sharing a live trip needs internet.';
    await Auth.withTok();
    final j = await Backend.api('lsStart', {
      'name': Auth.sess?.name ?? '',
      'dest': destName,
      if (dlat != null) 'dlat': dlat,
      if (dlng != null) 'dlng': dlng,
      'hours': hours,
    });
    token = toS(j['token']);
    until = nowMs() + hours * 3600000;
    dest = destName;
    Store.lsSet('lsTok', token);
    Store.lsSet('lsUntil', until);
    Store.lsSet('lsDest', dest);
    _loop();
    await _send();
    notifyListeners();
    return url;
  }

  Future<void> stop() async {
    final tk = token;
    _t?.cancel();
    _t = null;
    token = '';
    until = 0;
    Store.lsSet('lsTok', null);
    Store.lsSet('lsUntil', null);
    Store.lsSet('lsDest', null);
    notifyListeners();
    if (tk.isEmpty) return;
    try {
      await Auth.withTok();
      await Backend.api('lsStop', {'token': tk});
    } catch (_) {}
  }

  /// After the app restarts: keep sending while the link is still valid.
  void resume() {
    if (on) {
      _loop();
    } else if (token.isNotEmpty) {
      stop();
    }
  }

  void _loop() {
    _t?.cancel();
    _t = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!on) {
        stop();
        return;
      }
      _send();
    });
  }

  Future<void> _send() async {
    if (!on || !Auth.signedIn || !Net.online) return;
    try {
      var f = source?.call();
      if (f == null) {
        Position? p;
        try {
          p = await Geolocator.getCurrentPosition(
              locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 12)));
        } catch (_) {
          p = await Geolocator.getLastKnownPosition();
        }
        if (p == null) return;
        f = (lat: p.latitude, lng: p.longitude, h: p.heading.isNaN ? null : p.heading, spd: p.speed.isNaN ? 0.0 : p.speed, eta: null);
      }
      await Auth.withTok();
      final j = await Backend.api('lsPut', {
        'token': token,
        'lat': f.lat,
        'lng': f.lng,
        if (f.h != null) 'h': f.h,
        'spd': f.spd,
        if (f.eta != null) 'eta': f.eta,
      });
      if (j['live'] == false) {
        await stop(); // ended on the server (expired / stopped on another phone)
        return;
      }
      lastSent = nowMs();
      notifyListeners();
    } catch (_) {}
  }
}
