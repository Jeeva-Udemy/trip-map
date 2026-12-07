import '../core/models.dart';
import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';
import 'net.dart';

/// "Learn from users' picks": what people typed and which result they tapped, shared through the backend.
/// A pick is suggested to everyone once two different people chose it for the same words.
class Picks {
  static final Map<String, List<(String, String, double, double)>> _c = {};

  /// (name, label, lat, lng) picked by others for [q] near [b].
  static Future<List<(String, String, double, double)>> find(String q, Pt? b) async {
    final k = '${q.toLowerCase().trim()}|${b == null ? '' : '${b.lat.round()},${b.lng.round()}'}';
    final hit = _c[k];
    if (hit != null) return hit;
    if (!Backend.on || !Net.online || q.trim().length < 3) return const [];
    try {
      final j = await Backend.getAction(
          'action=picks&q=${Uri.encodeComponent(q.trim())}${b != null ? '&lat=${b.lat.toStringAsFixed(3)}&lng=${b.lng.toStringAsFixed(3)}' : ''}',
          ms: 5000);
      final l = asList(j['picks'])
          .map(asMap)
          .map((p) => (toS(p['name']), toS(p['label']), toD(p['lat']), toD(p['lng'])))
          .where((p) => p.$1.isNotEmpty && isFin(p.$3) && isFin(p.$4))
          .toList();
      if (_c.length > 200) _c.clear();
      return _c[k] = l;
    } catch (_) {
      return const [];
    }
  }

  /// Remember that [typed] led to this place (signed-in users only; quietly skipped otherwise).
  static void save(String typed, String name, String label, double lat, double lng) {
    final t = typed.trim();
    if (!Auth.signedIn || !Backend.on || !Net.online || t.length < 3 || !isFin(lat)) return;
    if (t.toLowerCase() == name.toLowerCase().trim()) return; // typed the exact name: nothing to learn
    Backend.api('pickSave', {'q': t, 'name': name, 'label': label, 'lat': lat, 'lng': lng}).catchError((_) => <String, dynamic>{});
  }
}
