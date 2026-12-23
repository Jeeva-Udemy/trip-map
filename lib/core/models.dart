import 'util.dart';

/// A named location (start, destination, stop).
class Pt {
  String name;
  double lat, lng;
  String label;
  Pt(this.name, this.lat, this.lng, [this.label = '']);
  LL get ll => LL(lat, lng);
  Map<String, dynamic> toJson() => {
        'name': name,
        'lat': lat,
        'lng': lng,
        if (label.isNotEmpty) 'label': label,
      };
  static Pt? fromJson(dynamic v) {
    if (v is! Map) return null;
    return Pt(toS(v['name']), toD(v['lat']), toD(v['lng']), toS(v['label']));
  }
}

/// A tourist place.
class Place {
  String n;
  double a, o;
  String t;
  double d;
  String src;
  List<Map<String, dynamic>> media; // community photos/videos on Google Drive: {id, type}
  String desc, cid, fee, own, season, tod, tip, pid;
  List<Map<String, dynamic>> pmedia;

  Place({
    required this.n,
    required this.a,
    required this.o,
    this.t = 'attraction',
    this.d = 0,
    this.src = '',
    List<Map<String, dynamic>>? media,
    this.desc = '',
    this.cid = '',
    this.fee = '',
    this.own = '',
    this.season = '',
    this.tod = '',
    this.tip = '',
    this.pid = '',
    List<Map<String, dynamic>>? pmedia,
  })  : media = media ?? [],
        pmedia = pmedia ?? [];

  LL get ll => LL(a, o);
  bool get hasMedia => media.isNotEmpty;

  /// Key used for visited places, selections and days: "Name@12.3456,78.9012"
  String get key => '$n@${a.toStringAsFixed(4)},${o.toStringAsFixed(4)}';

  Map<String, dynamic> toJson() => {
        'n': n,
        'a': a,
        'o': o,
        't': t,
        'd': d,
        if (src.isNotEmpty) 'src': src,
        if (media.isNotEmpty) 'media': media,
        if (desc.isNotEmpty) 'desc': desc,
        if (cid.isNotEmpty) 'cid': cid,
        if (fee.isNotEmpty) 'fee': fee,
        if (own.isNotEmpty) 'own': own,
        if (season.isNotEmpty) 'season': season,
        if (tod.isNotEmpty) 'tod': tod,
        if (tip.isNotEmpty) 'tip': tip,
        if (pid.isNotEmpty) 'pid': pid,
        if (pmedia.isNotEmpty) 'pmedia': pmedia,
      };

  static Place fromJson(dynamic v) {
    final m = asMap(v);
    return Place(
      n: toS(m['n']),
      a: toD(m['a']),
      o: toD(m['o']),
      t: toS(m['t']).isEmpty ? 'attraction' : toS(m['t']),
      d: toD(m['d']),
      src: toS(m['src']),
      media: asList(m['media']).map(asMap).toList(),
      desc: toS(m['desc']),
      cid: toS(m['cid']),
      fee: toS(m['fee']),
      own: toS(m['own']),
      season: toS(m['season']),
      tod: toS(m['tod']),
      tip: toS(m['tip']),
      pid: toS(m['pid']),
      pmedia: asList(m['pmedia']).map(asMap).toList(),
    );
  }

  Place copy() => Place.fromJson(toJson());
}

/// One turn-by-turn instruction: x = text, d = metres until the next one, y = type, m = modifier.
class RStep {
  String x, y, m;
  double d;

  /// Which kind of road this turn puts you on, like Google Maps: 'flyover' (bridge / flyover),
  /// 'service' (service road / exit), 'main' (stay on the main road at a fork) or '' (nothing special).
  String h;

  /// Lanes at this turn, left to right, '|' separated: each lane's arrows joined by '+', '*' = a lane you can use
  /// (e.g. "left|straight*|straight+right*"). Empty when the router doesn't know.
  String ln;
  RStep(this.x, this.d, this.y, this.m, {this.h = '', this.ln = ''});
  Map<String, dynamic> toJson() => {'x': x, 'd': d, 'y': y, 'm': m, if (h.isNotEmpty) 'h': h, if (ln.isNotEmpty) 'ln': ln};
  static RStep fromJson(dynamic v) {
    final j = asMap(v);
    return RStep(toS(j['x']), toD(j['d']), toS(j['y']), toS(j['m']), h: toS(j['h']), ln: toS(j['ln']));
  }
}

List<LL> ptsFrom(dynamic v) => asList(v).map(LL.fromJson).toList();
List<List<double>> ptsTo(List<LL> p) => p.map((q) => q.toJson()).toList();

/// Every n-th point so that at most [max] are kept (first and last always kept).
List<LL> thinPts(List<LL> p, int max) {
  if (p.length <= max) return p;
  final step = p.length / max;
  final out = <LL>[];
  for (var i = 0.0; i < p.length - 1; i += step) {
    out.add(p[i.floor()]);
  }
  out.add(p.last);
  return out;
}

/// A road leg between two points.
class Leg {
  List<LL> pts;
  double km, min;
  List<RStep> steps;
  bool straight;
  String src;
  Leg(this.pts, this.km, this.min, this.steps, {this.straight = false, this.src = ''});

  // for navigation: cumulative metres along the line
  List<double>? cum;
  double len = 0;

  /// Learned road crossings this route uses: id → metres along the line (see core/crossings.dart).
  Map<String, double> xs = {};

  /// Speed limits along the line, only where they change: [[point index, km/h], …] (0 = not known).
  /// From OSRM's maxspeed annotations or TomTom's speed-limit sections.
  List<List<int>> sl = [];

  /// Speed limit (km/h) at point [i] of the line; 0 = not known.
  int limitAt(int i) {
    if (sl.isEmpty || i < sl.first[0]) return 0;
    var lo = 0, hi = sl.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (sl[mid][0] <= i) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return sl[lo][1];
  }

  /// Turns one limit per segment (0 = unknown) into the change points kept in [sl].
  static List<List<int>> slFrom(List<int> perSeg) {
    final out = <List<int>>[];
    for (var i = 0; i < perSeg.length; i++) {
      if (out.isEmpty ? perSeg[i] != 0 : out.last[1] != perSeg[i]) out.add([i, perSeg[i]]);
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
        'pts': ptsTo(pts),
        'km': km,
        'min': min,
        'steps': steps.map((s) => s.toJson()).toList(),
        if (straight) 'straight': 1,
        if (src.isNotEmpty) 'src': src,
        if (sl.isNotEmpty) 'sl': sl,
      };

  static List<List<int>> slOf(dynamic v) =>
      asList(v).map((x) => asList(x)).where((x) => x.length >= 2).map((x) => [toI(x[0]), toI(x[1])]).toList();

  static Leg fromJson(dynamic v) {
    final j = asMap(v);
    return Leg(ptsFrom(j['pts']), toD(j['km']), toD(j['min']),
        asList(j['steps']).map(RStep.fromJson).toList(),
        straight: j['straight'] == 1 || j['straight'] == true, src: toS(j['src']))
      ..sl = slOf(j['sl']);
  }
}

class KmMin {
  double km, min;
  KmMin(this.km, this.min);
  Map<String, dynamic> toJson() => {'km': km, 'min': min};
  static KmMin fromJson(dynamic v) => KmMin(toD(asMap(v)['km']), toD(asMap(v)['min']));
}

/// Slow-traffic stretch of a route (indexes into pts, magnitude 1..4).
class Tr {
  int i0, i1, m;
  Tr(this.i0, this.i1, this.m);
  Map<String, dynamic> toJson() => {'i0': i0, 'i1': i1, 'm': m};
  static Tr fromJson(dynamic v) {
    final j = asMap(v);
    return Tr(toI(j['i0']), toI(j['i1']), toI(j['m']));
  }
}

/// One start→destination road route (possibly through stops).
class RouteAlt extends Leg {
  List<KmMin> legs;
  String via;
  double delay, free;
  List<Tr> traffic;

  /// Share of the distance on national / state highways and other main roads (0..1, -1 = unknown).
  /// Used to tell the "best road" apart from the merely fastest one.
  double major;
  RouteAlt(super.pts, super.km, super.min, super.steps,
      {List<KmMin>? legs, this.via = '', this.delay = 0, double? free, List<Tr>? traffic, super.src, this.major = -1})
      : legs = legs ?? [],
        traffic = traffic ?? [],
        free = free ?? min;

  @override
  Map<String, dynamic> toJson() => {
        ...super.toJson(),
        'legs': legs.map((l) => l.toJson()).toList(),
        'via': via,
        'delay': delay,
        'free': free,
        'traffic': traffic.map((t) => t.toJson()).toList(),
        'major': major,
      };
  static RouteAlt fromJson(dynamic v) {
    final j = asMap(v);
    return RouteAlt(ptsFrom(j['pts']), toD(j['km']), toD(j['min']), asList(j['steps']).map(RStep.fromJson).toList(),
        legs: asList(j['legs']).map(KmMin.fromJson).toList(),
        via: toS(j['via']),
        delay: toD(j['delay']),
        free: j['free'] == null ? null : toD(j['free']),
        traffic: asList(j['traffic']).map(Tr.fromJson).toList(),
        src: toS(j['src']),
        major: j['major'] == null ? -1 : toD(j['major']))
      ..sl = Leg.slOf(j['sl']);
  }
}

/// The chosen route of a trip with its alternatives.
class TripRoute extends RouteAlt {
  List<RouteAlt> alts;
  int sel;
  int t;
  TripRoute(RouteAlt r, this.alts, this.sel, this.t)
      : super(r.pts, r.km, r.min, r.steps,
            legs: r.legs, via: r.via, delay: r.delay, free: r.free, traffic: r.traffic, src: r.src, major: r.major) {
    sl = r.sl;
  }

  static TripRoute make(List<RouteAlt> l, int i) => TripRoute(l[i], l, i, nowMs());

  @override
  Map<String, dynamic> toJson() => {
        ...super.toJson(),
        'alts': alts.map((a) => a.toJson()).toList(),
        'sel': sel,
        't': t,
      };
  static TripRoute? fromJson(dynamic v) {
    if (v is! Map) return null;
    final j = asMap(v);
    final base = RouteAlt.fromJson(j);
    final alts = asList(j['alts']).map(RouteAlt.fromJson).toList();
    return TripRoute(base, alts, toI(j['sel']), toI(j['t']));
  }
}

class Viewed {
  String n, d;
  int t;
  double a, o;
  Viewed(this.n, this.t, this.d, this.a, this.o);
  Map<String, dynamic> toJson() => {'n': n, 't': t, 'd': d, 'a': a, 'o': o};
  static Viewed fromJson(String k, dynamic v) {
    final j = asMap(v);
    double a = toD(j['a'], double.nan), o = toD(j['o'], double.nan);
    if (a.isNaN) {
      final s = k.substring(k.lastIndexOf('@') + 1).split(',');
      a = toD(s.isNotEmpty ? s[0] : 0);
      o = toD(s.length > 1 ? s[1] : 0);
    }
    return Viewed(toS(j['n']), toI(j['t']), toS(j['d']), a, o);
  }
}

/// Photos / description of a place (Wikipedia, Commons, community uploads).
class Det {
  String text, credit;
  List<String> photos, videos, frames;
  Det({this.text = '', this.credit = '', List<String>? photos, List<String>? videos, List<String>? frames})
      : photos = photos ?? [],
        videos = videos ?? [],
        frames = frames ?? [];
  Map<String, dynamic> toJson() => {'text': text, 'photos': photos, 'videos': videos};
  static Det fromJson(dynamic v) {
    final j = asMap(v);
    return Det(
        text: toS(j['text']),
        photos: asList(j['photos']).map(toS).toList(),
        videos: asList(j['videos']).map(toS).toList());
  }
}

/// A trip (also a search result before it is saved: draft = true).
class Trip {
  String id = '';
  String name = '';
  String label = '';
  double lat = 0, lng = 0;
  String q = '', q0 = '';
  List<Place> places = [];
  TripRoute? route;
  Pt? from;
  List<Pt> stops = [];
  String stopSig = '';
  Map<String, int>? sel;
  Map<String, Viewed> viewed = {};
  Map<String, int> days = {};
  String dFrom = '', dTo = '';
  String status = 'planned';
  int created = 0, updated = 0;

  /// Edit counter: +1 on every save on any device. Sync keeps the copy with the higher rev (clocks of two phones can
  /// differ, so [updated] alone could pick the older edit); equal revs fall back to [updated].
  int rev = 0;
  String? title;
  KmMin? stats;
  int? completedAt;
  bool auto = false, quick = false, draft = false, deleted = false;
  Map<String, Det> det = {};
  List<Pt> alts = []; // "Not the right place?" alternatives
  String kind = '';
  List<dynamic> list = []; // private places (kind = myplaces)
  String uid = '';

  /// The road you actually travelled (GPS, recorded while live navigation / tracking is on).
  List<LL> track = [];

  /// How you came back home, for the trip video: {'same': true} or {'via': {name,lat,lng}, 'pts': [[lat,lng],…]}.
  Map<String, dynamic>? ret;

  /// Photo diary: photos taken during the trip, pinned where they were taken (GPS in the photo):
  /// {'id', 'path' (on this phone), 'lat', 'lng', 't' (ms), 'n' (caption)}.
  List<Map<String, dynamic>> photos = [];

  /// Money actually spent during the trip (Budget → Spent): {id, cat, amt, who, note, t, day}.
  List<Map<String, dynamic>> spend = [];

  /// The people on the trip, for "who paid" (Budget → Spent). Empty = just you.
  List<String> crew = [];

  /// Gate passes the user ticked as booked (ids, see LocalServices).
  List<String> booked = [];

  /// Days the user chose to keep all their places on, although they don't fit in the day ("Keep all").
  /// Day number → how many places it had then (asked again when that changes).
  Map<String, int> keepAll = {};

  Trip();

  bool get done => status == 'done';

  Map<String, dynamic> toJson({bool slim = false}) {
    if (deleted) return {'id': id, 'deleted': true, 'updated': updated, 'rev': rev, if (!slim && uid.isNotEmpty) 'uid': uid};
    if (kind.isNotEmpty) {
      return {'id': id, 'kind': kind, 'list': list, 'updated': updated, 'rev': rev, if (!slim && uid.isNotEmpty) 'uid': uid};
    }
    final r = route?.toJson();
    if (slim && r != null) {
      r.remove('pts');
      r.remove('steps');
      r.remove('alts');
      r.remove('traffic');
    }
    return {
      'id': id,
      'name': name,
      if (label.isNotEmpty) 'label': label,
      'lat': lat,
      'lng': lng,
      if (q.isNotEmpty) 'q': q,
      if (q0.isNotEmpty) 'q0': q0,
      'places': places.map((p) => p.toJson()).toList(),
      'route': r,
      'from': from?.toJson(),
      if (stops.isNotEmpty) 'stops': stops.map((s) => s.toJson()).toList(),
      if (stopSig.isNotEmpty) 'stopSig': stopSig,
      'sel': sel,
      'viewed': viewed.map((k, v) => MapEntry(k, v.toJson())),
      if (days.isNotEmpty) 'days': days,
      'dFrom': dFrom,
      'dTo': dTo,
      'status': status,
      'created': created,
      'updated': updated,
      'rev': rev,
      if (title != null) 'title': title,
      if (stats != null) 'stats': stats!.toJson(),
      if (completedAt != null) 'completedAt': completedAt,
      if (auto) 'auto': 1,
      if (quick) 'quick': true,
      if (draft) 'draft': true,
      if (!slim && det.isNotEmpty) 'det': det.map((k, v) => MapEntry(k, v.toJson())),
      if (alts.isNotEmpty) 'alts': alts.map((a) => a.toJson()).toList(),
      if (!slim && uid.isNotEmpty) 'uid': uid,
      if (track.isNotEmpty) 'track': ptsTo(slim ? thinPts(track, 800) : track),
      if (ret != null) 'ret': slim ? ({...ret!}..remove('pts')) : ret,
      if (photos.isNotEmpty) 'photos': photos,
      if (spend.isNotEmpty) 'spend': spend,
      if (crew.isNotEmpty) 'crew': crew,
      if (booked.isNotEmpty) 'booked': booked,
      if (keepAll.isNotEmpty) 'keepAll': keepAll,
    };
  }

  static Trip fromJson(dynamic v) {
    final j = asMap(v);
    final t = Trip()
      ..id = toS(j['id'])
      ..deleted = j['deleted'] == true
      ..updated = toI(j['updated'])
      ..rev = toI(j['rev'])
      ..kind = toS(j['kind'])
      ..list = asList(j['list'])
      ..name = toS(j['name'])
      ..label = toS(j['label'])
      ..lat = toD(j['lat'])
      ..lng = toD(j['lng'])
      ..q = toS(j['q'])
      ..q0 = toS(j['q0'])
      ..places = asList(j['places']).map(Place.fromJson).toList()
      ..route = TripRoute.fromJson(j['route'])
      ..from = Pt.fromJson(j['from'])
      ..stops = asList(j['stops']).map(Pt.fromJson).whereType<Pt>().toList()
      ..stopSig = toS(j['stopSig'])
      ..sel = j['sel'] is Map ? asMap(j['sel']).map((k, v) => MapEntry(k, 1)) : null
      ..viewed = asMap(j['viewed']).map((k, v) => MapEntry(k, Viewed.fromJson(k, v)))
      ..days = asMap(j['days']).map((k, v) => MapEntry(k, toI(v)))
      ..dFrom = toS(j['dFrom'])
      ..dTo = toS(j['dTo'])
      ..status = toS(j['status']).isEmpty ? 'planned' : toS(j['status'])
      ..created = toI(j['created'])
      ..title = j['title'] == null ? null : toS(j['title'])
      ..stats = j['stats'] is Map ? KmMin.fromJson(j['stats']) : null
      ..completedAt = j['completedAt'] == null ? null : toI(j['completedAt'])
      ..auto = j['auto'] == 1 || j['auto'] == true
      ..quick = j['quick'] == true
      ..draft = j['draft'] == true
      ..det = asMap(j['det']).map((k, v) => MapEntry(k, Det.fromJson(v)))
      ..alts = asList(j['alts']).map(Pt.fromJson).whereType<Pt>().toList()
      ..uid = toS(j['uid'])
      ..track = ptsFrom(j['track'])
      ..ret = j['ret'] is Map ? asMap(j['ret']) : null
      ..photos = asList(j['photos']).map(asMap).toList()
      ..spend = asList(j['spend']).map(asMap).toList()
      ..crew = asList(j['crew']).map(toS).where((x) => x.isNotEmpty).toList()
      ..booked = asList(j['booked']).map(toS).toList()
      ..keepAll = asMap(j['keepAll']).map((k, v) => MapEntry(k, toI(v)));
    return t;
  }

  Trip copy() => Trip.fromJson(deepCopy(toJson()));

  /// Display title: "Salem → Yercaud" or the custom title.
  String get titleText => title ?? '${from != null && from!.name.isNotEmpty ? '${from!.name} → ' : ''}$name';

  String get range {
    if (dFrom.isEmpty) return '';
    if (dFrom == dTo) return fd(dFrom, true);
    return '${fd(dFrom)} – ${fd(dTo, true)}';
  }

  int get nDays {
    final f = parseYmd(dFrom), t = parseYmd(dTo);
    if (f == null || t == null) return 1;
    final n = t.difference(f).inDays + 1;
    return n.clamp(1, 14);
  }

  /// The places chosen for the trip (all places when nothing was chosen).
  List<Place> get chosen {
    if (sel == null) return places;
    final a = places.where((p) => sel!.containsKey(p.key)).toList();
    return a.isNotEmpty ? a : places;
  }

  List<MapEntry<String, Viewed>> get visitedList {
    final ok = {for (final p in chosen) p.key};
    final l = viewed.entries.where((e) => ok.contains(e.key)).toList()
      ..sort((x, y) => x.value.t.compareTo(y.value.t));
    return l;
  }

  String get tstatus {
    if (status == 'done') return 'Completed';
    final d = today();
    if (dFrom.isNotEmpty && d.compareTo(dFrom) < 0) return 'Upcoming';
    if (dTo.isNotEmpty && d.compareTo(dTo) > 0) return 'Dates over';
    return 'Ongoing';
  }
}
