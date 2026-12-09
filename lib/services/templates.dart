import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';
import 'net.dart';

/// A ready-made trip ("Ooty 2 days", "Madurai temples") curated by an admin.
class TripTemplate {
  final String id, title, dest, about;
  final int days;
  final Map<String, dynamic> trip;
  TripTemplate(this.id, this.title, this.dest, this.about, this.days, this.trip);
  int get places => asList(trip['places']).length;
  static TripTemplate fromJson(dynamic v) {
    final j = asMap(v);
    return TripTemplate(toS(j['id']), toS(j['title']), toS(j['dest']), toS(j['about']), toI(j['days'], 1),
        j['trip'] is Map ? asMap(j['trip']) : asMap(asMap(v)['trip']));
  }
}

class Templates {
  static List<TripTemplate>? _list;
  static int _t = 0;

  /// The ready-made trips (kept on the phone, refreshed every hour when online).
  static Future<List<TripTemplate>> list({bool force = false}) async {
    if (!force && _list != null && nowMs() - _t < 3600000) return _list!;
    if (Backend.on && Net.online) {
      try {
        final j = await Backend.getAction('action=templates', ms: 15000);
        if (j['ok'] == true) {
          _list = asList(j['templates']).map(TripTemplate.fromJson).toList();
          _t = nowMs();
          Store.lsSet('tpls', asList(j['templates']));
          return _list!;
        }
      } catch (_) {}
    }
    _list ??= asList(Store.ls('tpls')).map(TripTemplate.fromJson).toList();
    return _list!;
  }

  /// A trip from a template, dated from [from] for the template's number of days (not saved yet).
  static Trip toTrip(TripTemplate t, String from) {
    final d = Trip.fromJson(t.trip);
    final f = parseYmd(from) ?? DateTime.now();
    d
      ..dFrom = ymd(f)
      ..dTo = ymd(f.add(Duration(days: t.days - 1)))
      ..title = t.title;
    return d;
  }

  /// The parts of a trip that make a template: places, choice, days — nothing personal (no start, no track).
  static Map<String, dynamic> slim(Trip t) => {
        'id': t.id,
        'name': t.name,
        if (t.label.isNotEmpty) 'label': t.label,
        'lat': t.lat,
        'lng': t.lng,
        if (t.q.isNotEmpty) 'q': t.q,
        'places': t.places.map((p) => (p.copy()..media = []..pmedia = []).toJson()).toList(),
        'sel': t.sel,
        if (t.days.isNotEmpty) 'days': t.days,
      };

  /// Admin: save the open trip as a template.
  static Future<void> save(Trip t, String title, String about) async {
    await Auth.withTok();
    await Backend.api('tplSave', {'title': title, 'about': about, 'days': t.nDays, 'trip': slim(t)});
    _list = null;
  }

  static Future<void> remove(String id) async {
    await Auth.withTok();
    await Backend.api('tplDel', {'id': id});
    _list = null;
  }
}
