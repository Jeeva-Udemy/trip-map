import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'backend.dart';
import 'net.dart';

/// A rental shop, a guide or a gate pass of one location, entered by an admin (Admin → Rentals & guides).
class LocalSvc {
  String id, kind, name, area, address, phone, whatsapp, opens, closes, covers, price, docs, link, note;
  double lat, lng;

  /// Serves (rental, guide) or applies (pass) within this many km; a pass with 0 is for that one place only.
  double radiusKm;

  /// Weekdays it is closed: 1 = Monday … 7 = Sunday.
  Set<int> closed;

  /// Rental: {'t': type, 'n': model, 'g': registration number, 'r': rate}.
  List<Map<String, dynamic>> vehicles;

  /// Pass: book at least this many days ahead.
  int daysBefore;
  bool active;

  LocalSvc({
    this.id = '',
    this.kind = 'rental',
    this.name = '',
    this.area = '',
    this.lat = 0,
    this.lng = 0,
    this.radiusKm = 0,
    this.address = '',
    this.phone = '',
    this.whatsapp = '',
    this.opens = '',
    this.closes = '',
    Set<int>? closed,
    List<Map<String, dynamic>>? vehicles,
    this.covers = '',
    this.price = '',
    this.docs = '',
    this.daysBefore = 0,
    this.link = '',
    this.note = '',
    this.active = true,
  })  : closed = closed ?? {},
        vehicles = vehicles ?? [];

  static LocalSvc fromJson(dynamic v) {
    final j = asMap(v);
    return LocalSvc(
      id: toS(j['id']),
      kind: toS(j['kind']),
      name: toS(j['name']),
      area: toS(j['area']),
      lat: toD(j['lat']),
      lng: toD(j['lng']),
      radiusKm: toD(j['radiusKm']),
      address: toS(j['address']),
      phone: toS(j['phone']),
      whatsapp: toS(j['whatsapp']),
      opens: toS(j['opens']),
      closes: toS(j['closes']),
      closed: toS(j['closedDays']).split(',').map((x) => toI(x)).where((d) => d >= 1 && d <= 7).toSet(),
      vehicles: asList(j['vehicles']).map(asMap).toList(),
      covers: toS(j['covers']),
      price: toS(j['price']),
      docs: toS(j['docs']),
      daysBefore: toI(j['daysBefore']),
      link: toS(j['link']),
      note: toS(j['note']),
      active: j['active'] != false,
    );
  }

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'name': name,
        'area': area,
        'lat': lat,
        'lng': lng,
        'radiusKm': radiusKm,
        'address': address,
        'phone': phone,
        'whatsapp': whatsapp,
        'opens': opens,
        'closes': closes,
        'closedDays': (closed.toList()..sort()).join(','),
        'vehicles': vehicles,
        'covers': covers,
        'price': price,
        'docs': docs,
        'daysBefore': daysBefore,
        'link': link,
        'note': note,
      };

  bool get isPass => kind == 'pass';

  /// Does it serve / apply to this place?
  bool coversPlace(String n, double a, double o) {
    final km = hav(lat, lng, a, o);
    if (radiusKm > 0) return km <= radiusKm;
    // only that one place: practically the same spot, or the same name close by (maps put one place at slightly
    // different points, big parks by a few km)
    if (km < .1) return true;
    final x = acNorm(area), y = acNorm(n);
    return km < 5 && x.length > 3 && y.length > 3 && (x == y || ' $y '.contains(' $x ') || ' $x '.contains(' $y '));
  }

  // ---- opening hours ----
  static int? _min(String t) {
    final p = t.split(':');
    return p.length == 2 ? toI(p[0]) * 60 + toI(p[1]) : null;
  }

  static String _clock(int m) => hm(DateTime(2000, 1, 1, (m ~/ 60) % 24, m % 60));

  bool get allDay => opens == '00:00' && closes == '24:00';

  /// Open at [d]? null = the hours are not known.
  bool? openAt(DateTime d) {
    final o = _min(opens), c = _min(closes);
    if (o == null || c == null) return closed.contains(d.weekday) ? false : null;
    final m = d.hour * 60 + d.minute;
    if (o < c) return !closed.contains(d.weekday) && m >= o && m < c;
    // open past midnight (18:00–02:00): the early hours belong to the day before
    if (m < c) return !closed.contains(d.weekday == 1 ? 7 : d.weekday - 1);
    return !closed.contains(d.weekday) && m >= o;
  }

  /// "9:00 am – 8:00 pm · closed Sun", "Open 24 hours" or "" (not known).
  String get hoursText {
    const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final o = _min(opens), c = _min(closes);
    final days = closed.toList()..sort();
    return [
      if (allDay) 'Open 24 hours' else if (o != null && c != null) '${_clock(o)} – ${_clock(c)}',
      if (days.isNotEmpty) 'closed ${days.map((d) => wd[d - 1]).join(', ')}',
    ].join(' · ');
  }

  // ---- contact ----
  List<String> get phones => phone.split(',').map((x) => x.trim()).where((x) => x.isNotEmpty).toList();

  static String telUrl(String p) => 'tel:${p.replaceAll(RegExp(r'[^\d+]'), '')}';

  /// wa.me needs the country code: a plain 10-digit number is an Indian one.
  static String waUrl(String p) {
    var d = p.replaceAll(RegExp(r'\D'), '');
    if (!p.trim().startsWith('+')) {
      if (d.length == 11 && d.startsWith('0')) d = d.substring(1);
      if (d.length == 10) d = '91$d';
    }
    return 'https://wa.me/$d';
  }

  // ---- gate pass ----
  /// The last day to book it for a trip starting on [from] (yyyy-mm-dd); null when not known.
  DateTime? bookBy(String from) {
    final f = parseYmd(from);
    return f == null || daysBefore <= 0 ? null : DateTime(f.year, f.month, f.day - daysBefore);
  }
}

/// A pass a trip needs, and the trip's places it is for.
class PassNeed {
  final LocalSvc s;
  final List<String> at;
  PassNeed(this.s, this.at);
}

/// Rentals, guides and gate passes around a destination. One request per area, kept on the phone for offline use.
class LocalServices extends ChangeNotifier {
  static final i = LocalServices._();
  LocalServices._();

  final Map<String, List<LocalSvc>> _area = {};
  final Map<String, int> _t = {};
  Map<String, LocalSvc> _all = {};

  Iterable<LocalSvc> get all => _all.values;

  /// Replaces what is loaded (also used by the tests).
  void setArea(String k, List<LocalSvc> l) {
    _area.remove(k); // the newest answer wins when two areas overlap
    _area[k] = l;
    _all = {
      for (final x in _area.values)
        for (final s in x) s.id: s
    };
    notifyListeners();
  }

  Future<void> loadNear(double lat, double lng, {bool force = false}) async {
    final k = '${lat.toStringAsFixed(1)},${lng.toStringAsFixed(1)}';
    if (!force && _area.containsKey(k) && nowMs() - (_t[k] ?? 0) < 1800000) return;
    if (Backend.on && Net.online) {
      try {
        final j = await Backend.getAction('action=services&lat=$lat&lng=$lng&r=100000', ms: 12000);
        // (an older backend answers ok without the list: nothing to keep)
        if (j['ok'] == true && j['services'] is List) {
          _t[k] = nowMs();
          Store.put('r', 'sv:$k', j['services']);
          setArea(k, asList(j['services']).map(LocalSvc.fromJson).toList());
          return;
        }
      } catch (_) {}
    }
    // offline, or the server could not be reached: what was saved last time
    if (_area.containsKey(k)) return;
    final c = asList(Store.get('r', 'sv:$k'));
    if (c.isNotEmpty) setArea(k, c.map(LocalSvc.fromJson).toList());
  }

  /// An admin changed something: forget everything and load the open trip's area again.
  void changed(Trip? open) {
    _area.clear();
    _t.clear();
    _all = {};
    notifyListeners();
    if (open != null) loadNear(open.lat, open.lng, force: true);
  }

  // ---- what applies where ----
  List<LocalSvc> forPlace(Place p, {String? kind}) =>
      _sorted(all.where((s) => (kind == null || s.kind == kind) && s.coversPlace(p.n, p.a, p.o)), p.a, p.o);

  /// For the place lists: this very place needs a pass that isn't booked in trip [t] yet. (A pass for a whole area,
  /// like a hill station's e-pass, is told once for the trip instead of on every place.)
  bool needsPass(Place p, [Trip? t]) => all.any((s) =>
      s.isPass && s.radiusKm <= 10 && (t == null || !t.booked.contains(s.id)) && s.coversPlace(p.n, p.a, p.o));

  /// Rentals and guides for a trip: those serving its destination or one of its chosen places.
  List<LocalSvc> forTrip(Trip t, String kind) {
    final ps = t.chosen;
    return _sorted(
        all.where((s) => s.kind == kind && (s.coversPlace(t.name, t.lat, t.lng) || ps.any((p) => s.coversPlace(p.n, p.a, p.o)))),
        t.lat,
        t.lng);
  }

  /// The passes a trip needs (for its destination and the chosen places not visited yet).
  List<PassNeed> passesFor(Trip t) {
    final out = <PassNeed>[];
    final ps = t.chosen.where((p) => !t.viewed.containsKey(p.key)).toList();
    for (final s in _sorted(all.where((s) => s.isPass), t.lat, t.lng)) {
      final at = [
        if (s.coversPlace(t.name, t.lat, t.lng)) t.name,
        for (final p in ps)
          if (s.coversPlace(p.n, p.a, p.o)) p.n
      ];
      if (at.isNotEmpty) out.add(PassNeed(s, at.toSet().toList()));
    }
    return out;
  }

  List<PassNeed> toBook(Trip t) => passesFor(t).where((x) => !t.booked.contains(x.s.id)).toList();

  static List<LocalSvc> _sorted(Iterable<LocalSvc> l, double a, double o) =>
      l.toList()..sort((x, y) => hav(a, o, x.lat, x.lng).compareTo(hav(a, o, y.lat, y.lng)));

  // ---- admin ----
  /// The app can be newer than the server: say what to do instead of "Unknown action."
  static Future<Map<String, dynamic>> _api(String action, Map<String, dynamic> data) async {
    try {
      return await Backend.api(action, data);
    } on ServerErr catch (e) {
      if (!e.message.contains('Unknown action')) rethrow;
      throw 'The server is older than this app. On GitHub run Actions → “Deploy backend (Neon)” with the same branch '
          'as this app, then try again.';
    }
  }

  static Future<List<LocalSvc>> adminList(String q) async {
    final j = await _api('svList', {'q': q});
    return asList(j['services']).map(LocalSvc.fromJson).toList();
  }

  static Future<void> save(LocalSvc s) =>
      _api('svSave', {if (s.id.isNotEmpty) 'id': s.id, 'item': s.toJson()});
  static Future<void> setActive(String id, bool on) => _api('svSetActive', {'id': id, 'active': on});
  static Future<void> remove(String id) => _api('svDel', {'id': id});
}
