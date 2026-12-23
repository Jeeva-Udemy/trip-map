import 'package:flutter/foundation.dart';

import '../core/crossings.dart';
import '../core/log.dart';
import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';
import 'net.dart';
import 'offline_router.dart';

/// Road crossings missing on the map, learned while you drive (see core/crossings.dart for how).
///
/// A crossing you drove is on your own map and routes at once. It is also sent to the server (only the two ends of
/// the crossing, never your trip); other people get it once two different drivers have used it.
class Crossings extends ChangeNotifier {
  static final i = Crossings._();
  Crossings._();

  final _find = TurnFinder();
  final _m = <String, Crossing>{};
  bool _loaded = false;

  /// Called when a new crossing was learned from your own driving.
  static void Function(Crossing x)? onNew;

  void _load() {
    if (_loaded) return;
    _loaded = true;
    for (final v in Store.all('x')) {
      final x = Crossing.fromJson(v);
      if (x.id.isNotEmpty) _m[x.id] = x;
    }
  }

  /// The crossings to draw and to route over (not those that turned out to be closed).
  List<Crossing> get list {
    _load();
    return [for (final x in _m.values) if (x.miss < 3) x];
  }

  /// [p] with the long ways round replaced by known crossings ([p] itself when there are none).
  Leg apply(Leg p, {double after = 0}) {
    final l = list;
    return l.isEmpty ? p : useCrossings(p, l, after: after);
  }

  List<RouteAlt> applyAll(List<RouteAlt> l) => [for (final r in l) apply(r) as RouteAlt];

  // ---------------------------------------------------------------- learning
  /// Every GPS fix while tracking. [route]: the road being followed, if any.
  void fix(Fix f, Leg? route) {
    final t = _find.add(f);
    if (t == null) return;
    // ordinary turns are only interesting when they are not the ones the route asked for
    if (route == null ? !t.uturn : routeMakes(route, t)) return;
    _check(t);
  }

  void stop() => _find.reset();

  bool _busy = false;
  int _askT = 0;

  Future<void> _check(MadeTurn t) async {
    if (!Net.online || _busy || nowMs() - _askT < 20000) {
      _later(t);
      return;
    }
    _busy = true;
    _askT = nowMs();
    try {
      await _learn(t);
    } catch (e) {
      Log.add('crossing: check failed ($e)');
      _later(t);
    } finally {
      _busy = false;
    }
  }

  /// No signal (or the road server is busy): looked at again later.
  void _later(MadeTurn t) {
    final ks = Store.keys('xq');
    if (ks.length >= 20) Store.del('xq', ks.first);
    Store.put('xq', 'q${nowMs()}', t.toJson());
  }

  Future<void> _learn(MadeTurn t) async {
    final q = '[out:json][timeout:25];way(around:700,${t.apex.a.toStringAsFixed(6)},${t.apex.o.toStringAsFixed(6)})["highway"];'
        'out body qt;node(w);out skel qt;';
    final g = RoadGraph.fromOverpass(await OfflineRouter.ask(q));
    if (g.from.isEmpty) return;
    final x = findCrossing(t, g, 'x${nowMs()}');
    if (x == null) return;
    _load();
    for (final k in _m.values) {
      if (!k.same(x)) continue;
      k.merge(x);
      k.own = true;
      k.sent = false; // driven again: counts as a confirmation on the server
      await _save(k);
      return;
    }
    _m[x.id] = x;
    Log.add('crossing: learned one at ${x.mid.a.toStringAsFixed(5)}, ${x.mid.o.toStringAsFixed(5)}');
    onNew?.call(x);
    await _save(x);
  }

  Future<void> _save(Crossing x) async {
    await Store.put('x', x.id, x.toJson());
    notifyListeners();
    await _send(x);
  }

  Future<void> _send(Crossing x) async {
    // only when signed in already: never a sign-in pop-up while driving
    if (x.sent || !x.own || !Backend.on || !Net.online || !Auth.signedIn || !Auth.tokValid()) return;
    try {
      await Backend.api('lnAdd', {'a': x.a.toJson(), 'b': x.b.toJson(), 'hi': x.hIn, 'ho': x.hOut});
      x.sent = true;
      await Store.put('x', x.id, x.toJson());
    } catch (_) {}
  }

  /// You left the route at [p]: when it had asked for a crossing right there and you drove on, the crossing may be
  /// closed. After three times in a row it is not used any more (driving it once brings it back).
  void left(Leg? route, LL p, double? h) {
    if (route == null || h == null) return;
    for (final id in route.xs.keys) {
      final x = _m[id];
      if (x == null) continue;
      for (final y in [x, x.back()]) {
        final d = havLL(y.a, p) * 1000;
        if (d < 25 || d > 300 || angDiff(h, y.hIn) > 40 || angDiff(bearing(y.a, p), y.hIn) > 40) continue;
        x.miss++;
        Store.put('x', x.id, x.toJson());
        if (x.miss >= 3) notifyListeners();
        break;
      }
    }
  }

  // ---------------------------------------------------------------- other drivers' crossings
  LL? _at;
  int _t = 0;
  bool _getting = false;

  /// Crossings within ~40 km of [p] (asked again after 10 minutes or 15 km), and what was left to check or send.
  Future<void> refresh(LL p) async {
    if (_getting || !Net.online) return;
    if (_at != null && nowMs() - _t < 600000 && havLL(_at!, p) < 15) return;
    _getting = true;
    _at = p;
    _t = nowMs();
    _load();
    try {
      if (Backend.on) {
        final j = await Backend.getAction('action=links&lat=${p.a}&lng=${p.o}&r=40000', ms: 12000);
        if (j['ok'] == true) _merge(asList(j['links']));
      }
    } catch (_) {
    } finally {
      _getting = false;
    }
    _pending(); // in the background: nobody waits for it
  }

  void _merge(List<dynamic> l) {
    var ch = false;
    for (final v in l) {
      final m = asMap(v);
      final x = Crossing(toS(m['id']), LL(toD(m['alat']), toD(m['alng'])), LL(toD(m['blat']), toD(m['blng'])), toD(m['hi']), toD(m['ho']),
          n: toI(m['n'], 1), own: false, sent: true);
      if (x.id.isEmpty || _m.values.any((k) => k.id == x.id || k.same(x))) continue;
      _m[x.id] = x;
      Store.put('x', x.id, x.toJson());
      ch = true;
    }
    if (ch) notifyListeners();
  }

  Future<void> _pending() async {
    for (final x in _m.values.where((x) => x.own && !x.sent).toList()) {
      await _send(x);
    }
    for (final k in Store.keys('xq')) {
      if (!Net.online || _busy) return;
      final t = MadeTurn.fromJson(Store.get('xq', k));
      _busy = true;
      try {
        await _learn(t);
        await Store.del('xq', k);
      } catch (_) {
        return; // the road server is busy: next time
      } finally {
        _busy = false;
      }
    }
  }
}
