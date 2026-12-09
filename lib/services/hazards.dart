import 'package:flutter/foundation.dart';

import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';
import 'map_extras.dart';
import 'net.dart';

/// A road hazard reported by a driver: speed breaker, pothole, police check, accident, water on the road.
class Hazard {
  final String id, type;
  final double lat, lng;
  final double? h;
  final int ups, downs, t;
  Hazard(this.id, this.type, this.lat, this.lng, this.h, this.ups, this.downs, this.t);
  LL get ll => LL(lat, lng);
  static Hazard fromJson(dynamic v) {
    final j = asMap(v);
    return Hazard(toS(j['id']), toS(j['type']), toD(j['lat']), toD(j['lng']), j['h'] == null ? null : toD(j['h']),
        toI(j['ups']), toI(j['downs']), toI(j['t']));
  }
}

/// Community hazard reports (Waze-style): one tap to report while navigating, a spoken warning ~300 m before.
class Hazards extends ChangeNotifier {
  static final i = Hazards._();
  Hazards._();

  /// type → (emoji, name). Speed breakers stay for months, police checks for 2 hours (set on the server).
  static const kinds = {
    'breaker': ('🚧', 'Speed breaker'),
    'pothole': ('🕳️', 'Pothole'),
    'police': ('👮', 'Police check'),
    'accident': ('💥', 'Accident'),
    'flood': ('🌊', 'Water on road'),
    'other': ('⚠️', 'Other hazard'),
  };

  List<Hazard> list = [];
  LL? _at;
  int _t = 0;
  bool _busy = false;

  /// Hazards within ~40 km of [p]; asked again after 3 minutes or 15 km.
  Future<void> refresh(LL p, {bool force = false}) async {
    if (_busy || !Backend.on || !Net.online) return;
    if (!force && _at != null && nowMs() - _t < 180000 && havLL(_at!, p) < 15) return;
    _busy = true;
    try {
      final j = await Backend.getAction('action=hazards&lat=${p.a}&lng=${p.o}&r=40000', ms: 12000);
      if (j['ok'] == true) {
        list = asList(j['hazards']).map(Hazard.fromJson).toList();
        _at = p;
        _t = nowMs();
        _draw();
        notifyListeners();
      }
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  bool shown = false;

  /// Hazards drawn on the map (while navigating).
  void show(bool v) {
    shown = v;
    _draw();
  }

  void _draw() {
    MapExtras.i.set(
        'hz',
        !shown
            ? const []
            : [
                for (final h in list)
                  XPt(h.ll, '!', h.type == 'police' ? '#3949ab' : (h.type == 'accident' ? '#d93025' : '#e8710a'),
                      label: kinds[h.type]?.$2 ?? 'Hazard', kind: 'hz:${h.id}'),
              ]);
  }

  /// Report a hazard where you are. Returns null when sent, else why not.
  Future<String?> report(String type, LL p, double? heading) async {
    if (!Auth.signedIn) return 'Sign in with Google to report hazards.';
    if (!Net.online) return 'Reporting needs internet.';
    try {
      await Auth.withTok();
      final j = await Backend.api('hzAdd', {'type': type, 'lat': p.a, 'lng': p.o, if (heading != null) 'h': heading});
      if (j['merged'] != true) {
        list = [...list, Hazard(toS(j['id']), type, p.a, p.o, heading, 1, 0, nowMs())];
        _draw();
        notifyListeners();
      }
      return null;
    } catch (e) {
      return e is String ? e : 'Could not send the report.';
    }
  }

  /// "Still there" / "Not there any more".
  Future<void> vote(String id, bool up) async {
    if (!Auth.signedIn || !Net.online) return;
    try {
      await Auth.withTok();
      await Backend.api('hzVote', {'id': id, 'up': up});
      if (!up) {
        list = list.where((h) => h.id != id).toList();
        _draw();
        notifyListeners();
      }
    } catch (_) {}
  }

  /// Hazards near [p] (straight line), for the per-fix check of what lies ahead on the route.
  Iterable<Hazard> near(LL p, double km) => list.where((h) => havLL(h.ll, p) <= km);

  /// Angle between two headings (0..180).
  static double turn(double a, double b) {
    final d = (a - b).abs() % 360;
    return d > 180 ? 360 - d : d;
  }
}
