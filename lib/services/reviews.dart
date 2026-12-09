import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';
import 'net.dart';

class Rating {
  final double avg;
  final int count;
  const Rating(this.avg, this.count);
  String get text => '★ ${avg.toStringAsFixed(1)} ($count)';
}

class Review {
  final int stars, t;
  final String text, name;
  Review(this.stars, this.text, this.name, this.t);
}

/// 1–5 stars and a short line per place. Reviews are checked by an admin (Admin → ⭐ Reviews) before
/// everyone sees them; the average shows in the place details and ranks the planner's search results.
class Reviews extends ChangeNotifier {
  static final i = Reviews._();
  Reviews._();

  /// Same key as the server: lower-case name @ lat,lng (3 decimals).
  static String key(String n, double a, double o) => '${n.toLowerCase().trim()}@${a.toStringAsFixed(3)},${o.toStringAsFixed(3)}';

  final Map<String, Rating> _r = {};
  final Set<String> _areas = {};

  Rating? of(Place p) => _r[key(p.n, p.a, p.o)];

  /// Ratings of all places around a point (one request per area).
  Future<void> loadNear(double lat, double lng, {int r = 30000}) async {
    final ak = '${lat.toStringAsFixed(1)},${lng.toStringAsFixed(1)}:$r';
    if (!Backend.on || !Net.online || !_areas.add(ak)) return;
    try {
      final j = await Backend.getAction('action=ratings&lat=$lat&lng=$lng&r=$r', ms: 12000);
      for (final x in asList(j['ratings'])) {
        final m = asMap(x);
        _r[toS(m['k'])] = Rating(toD(m['avg']), toI(m['count']));
      }
      notifyListeners();
    } catch (_) {
      _areas.remove(ak);
    }
  }

  /// The approved reviews of one place, newest first.
  Future<(Rating?, List<Review>)> forPlace(Place p) async {
    final j = await Backend.getAction(
        'action=reviews&n=${Uri.encodeComponent(p.n)}&lat=${p.a}&lng=${p.o}', ms: 12000);
    final l = asList(j['reviews'])
        .map(asMap)
        .map((r) => Review(toI(r['stars']), toS(r['text']), toS(r['uname']), toI(r['t'])))
        .toList();
    final c = toI(j['count']);
    final rt = c > 0 ? Rating(toD(j['avg']), c) : null;
    if (rt != null) {
      _r[key(p.n, p.a, p.o)] = rt;
      notifyListeners();
    }
    return (rt, l);
  }

  /// Your own review of a place (null when you haven't written one): stars, text, status.
  Future<Map<String, dynamic>?> mine(Place p) async {
    if (!Auth.signedIn) return null;
    await Auth.withTok();
    final j = await Backend.api('rvMine', {'name': p.n, 'lat': p.a, 'lng': p.o});
    return j['review'] is Map ? asMap(j['review']) : null;
  }

  Future<void> add(Place p, int stars, String text) async {
    await Auth.withTok();
    await Backend.api('rvAdd', {
      'name': p.n,
      'lat': p.a,
      'lng': p.o,
      'stars': stars,
      'text': text.trim(),
      'uname': (Auth.sess?.name ?? '').split(' ').first,
    });
  }

  /// Planner ranking: a place with good reviews counts as if it were a little closer (up to ~3 km).
  double bonusKm(Place p) {
    final r = of(p);
    if (r == null) return 0;
    final w = r.count >= 5 ? 1.0 : r.count / 5;
    return (r.avg - 3) * 1.5 * w;
  }
}

/// Contributor points and badges (approved places, photos, entry fees, best times, reviews).
class Points {
  static Map<String, dynamic>? _mine;
  static int _t = 0;

  static Future<Map<String, dynamic>?> mine({bool force = false}) async {
    if (!Auth.signedIn || !Backend.on || !Net.online) return _mine;
    if (!force && _mine != null && nowMs() - _t < 600000) return _mine;
    try {
      await Auth.withTok();
      _mine = await Backend.api('points');
      _t = nowMs();
    } catch (_) {}
    return _mine;
  }

  static Future<List<Map<String, dynamic>>> leaders() async {
    final j = await Backend.getAction('action=leaders', ms: 12000);
    return asList(j['leaders']).map(asMap).toList();
  }
}
