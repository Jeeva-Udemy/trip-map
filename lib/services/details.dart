import '../core/models.dart';
import '../core/util.dart';
import 'backend.dart';
import 'net.dart';
import 'routing.dart';

/// Photos & description of a place (Wikipedia + Wikimedia Commons + community uploads).
class Details {
  static Future<List<Map<String, dynamic>>> _pages(String url) async {
    try {
      final j = asMap(await Net.getJson(url, ms: 15000));
      final q = asMap(j['query']);
      if (q.isEmpty) return [];
      return asMap(q['pages']).values.map(asMap).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<Det> wiki(String n, String d, Map<String, Det> cache) async {
    if (cache.containsKey(n)) return cache[n]!;
    if (!Net.online) return Det();
    final ws = n.toLowerCase().split(RegExp(r'\W+')).where((w) => w.length > 3).toList();
    bool ok(String t) {
      t = t.toLowerCase();
      return ws.isEmpty || ws.any((w) => t.contains(w));
    }

    final qq = Uri.encodeComponent('$n $d');
    const base = '?action=query&format=json&origin=*&generator=search&gsrsearch=';
    final wu =
        'https://en.wikipedia.org/w/api.php$base$qq&gsrlimit=1&prop=pageimages|extracts&piprop=thumbnail&pithumbsize=700&exintro=1&explaintext=1&exsentences=4';
    const c = 'https://commons.wikimedia.org/w/api.php$base';
    const f = '&gsrnamespace=6&gsrlimit=8&prop=imageinfo&iiprop=url|mime&iiurlwidth=500';
    final r = await Future.wait([
      _pages(wu),
      _pages('$c$qq$f'),
      _pages('$c${Uri.encodeComponent('filetype:video $n $d')}$f'),
    ]);
    final w = r[0].isNotEmpty && ok(toS(r[0][0]['title'])) ? r[0][0] : <String, dynamic>{};
    final o = Det(text: toS(w['extract']));
    final th = asMap(w['thumbnail']);
    if (th['source'] != null) o.photos.add(toS(th['source']));
    for (final q in r[1]) {
      final ii = asList(q['imageinfo']);
      if (ii.isEmpty) continue;
      final i = asMap(ii.first);
      final u = toS(i['thumburl']).isNotEmpty ? toS(i['thumburl']) : toS(i['url']);
      if (ok(toS(q['title'])) && RegExp(r'image/(jpeg|png)').hasMatch(toS(i['mime'])) && !o.photos.contains(u)) {
        o.photos.add(u);
      }
    }
    for (final q in r[2]) {
      final ii = asList(q['imageinfo']);
      if (ii.isEmpty) continue;
      final i = asMap(ii.first);
      if (ok(toS(q['title'])) && RegExp('video|webm|ogg').hasMatch(toS(i['mime']))) o.videos.add(toS(i['url']));
    }
    cache[n] = o;
    return o;
  }

  /// Community places use their uploaded photos/videos first.
  static Future<Det> placeInfo(Place p, String destName, Map<String, Det> cache) async {
    Det w;
    try {
      w = await wiki(p.n, destName, cache);
    } catch (_) {
      w = Det();
    }
    if (p.pid.isNotEmpty) {
      final o = Det(text: p.desc, credit: p.desc.isNotEmpty ? 'Your private place' : '');
      if (o.text.isEmpty) o.text = w.text;
      o.photos.addAll(w.photos);
      return o;
    }
    if (p.media.isEmpty && p.cid.isEmpty) return w;
    final o = Det(text: p.desc, credit: p.desc.isNotEmpty ? 'Added by a traveller, checked by admin' : '');
    for (final m in p.media) {
      if (m['type'] == 'video') {
        o.frames.add(toS(m['id']));
      } else {
        o.photos.add(Backend.dimg(toS(m['id'])));
      }
    }
    if (o.text.isEmpty) {
      o.text = w.text;
      o.credit = '';
    }
    o.photos.addAll(w.photos);
    o.videos = w.videos;
    return o;
  }
}

/// A way of getting somewhere, shown in the place details and the route panel.
class Journey {
  double dist = 0, dur = 0;
  String label = '';
  List<Seg> segs = [];
  List<FlowStep> flow = [];
  List<List<String>> rows = [];
  List<LL> pts = [];
  List<RStep> steps = [];
  String note = '';
  String? err;
  Leg? leg; // the road leg for navigation
}

class Seg {
  List<LL> pts;
  String c;
  bool dash;
  Seg(this.pts, this.c, {this.dash = false});
}

class FlowStep {
  String ic, t, s;
  String? linkText, linkUrl;
  FlowStep(this.ic, this.t, this.s, [this.linkText, this.linkUrl]);
}

const modes = {
  'foot': ['🚶', 'Walk', '#00acc1'],
  'bike': ['🚲', 'Cycle', '#fb8c00'],
  'moto': ['🏍', 'Bike', '#6d4c41'],
  'car': ['🚗', 'Car', '#e53935'],
  'train': ['🚆', 'Train', '#8e24aa'],
  'bus': ['🚌', 'Bus', '#00897b'],
};

/// Train and bus journeys (estimates) + road journeys for the place details.
class Transit {
  static Journey mk(Leg l, LL a, LL b, String c) {
    final pts = l.pts;
    final j = Journey()
      ..dist = l.km
      ..dur = l.min
      ..pts = pts
      ..steps = l.steps
      ..leg = l
      ..segs = pts.isEmpty
          ? [Seg([a, b], c, dash: true)]
          : [Seg([a, pts.first], c, dash: true), Seg(pts, c), Seg([pts.last, b], c, dash: true)]
      ..rows = l.steps.map((t) => [t.x, t.d >= 1000 ? '${(t.d / 1000).toStringAsFixed(1)} km' : '${t.d.round()} m']).toList();
    return j;
  }

  static final Map<String, Place> _stc = {};

  static Future<List<Place>?> _ttStations(LL a, int r) async {
    if (!Net.ttOn()) return null;
    try {
      final j = asMap(await Net.getJson(
          '${Net.ttBase()}search/2/nearbySearch/.json?lat=${a.a}&lon=${a.o}&radius=$r&limit=15&categorySet=7380&language=en-GB&${Net.ttQ()}',
          ms: 12000));
      return asList(j['results']).map(asMap).where((x) => x['poi'] != null && x['position'] != null).map((x) {
        final pos = asMap(x['position']);
        return Place(
            n: toS(asMap(x['poi'])['name']),
            a: toD(pos['lat']),
            o: toD(pos['lon']),
            d: hav(a.a, a.o, toD(pos['lat']), toD(pos['lon'])));
      }).toList();
    } catch (e) {
      Net.ttFail(e);
      return null;
    }
  }

  static Future<List<Place>?> _osmStations(LL a, int r, Future<Map<String, dynamic>> Function(String) overpass) async {
    final q =
        '[out:json][timeout:25];nwr["railway"="station"]["station"!~"subway|light_rail|monorail|tram"](around:$r,${a.a},${a.o});out center 30;';
    try {
      final j = await overpass(q);
      final o = <Place>[];
      for (final ev in asList(j['elements'])) {
        final e = asMap(ev), t = asMap(e['tags']);
        final la = e['lat'] ?? asMap(e['center'])['lat'], lo = e['lon'] ?? asMap(e['center'])['lon'];
        if (la == null) continue;
        final n = toS(t['name:en']).isNotEmpty
            ? toS(t['name:en'])
            : toS(t['name']).isNotEmpty
                ? toS(t['name'])
                : 'Railway station';
        o.add(Place(n: n, a: toD(la), o: toD(lo), d: hav(a.a, a.o, toD(la), toD(lo))));
      }
      return o;
    } catch (_) {
      return null;
    }
  }

  /// nearest useful railway station; junctions/central stations count as a bit closer
  static Future<Place?> station(LL a, int r, Future<Map<String, dynamic>> Function(String) overpass) async {
    final k = '${a.a.toStringAsFixed(3)},${a.o.toStringAsFixed(3)}:$r';
    if (_stc.containsKey(k)) return _stc[k];
    var l = await _ttStations(a, r);
    if (l == null || l.isEmpty) l = await _osmStations(a, r, overpass);
    l = (l ?? []).where((x) => !RegExp('metro|monorail|tram', caseSensitive: false).hasMatch(x.n)).toList();
    if (l.isEmpty) return null;
    double sc(Place x) =>
        x.d *
        (RegExp(r'junction|\bjn\b|central|terminus|cantonment|city', caseSensitive: false).hasMatch(x.n) ? .55 : 1) *
        (RegExp(r'\bhalt\b|\bph\b', caseSensitive: false).hasMatch(x.n) ? 3 : 1);
    l.sort((x, y) => sc(x).compareTo(sc(y)));
    _stc[k] = l.first;
    return l.first;
  }

  static Leg straightLeg(LL a, LL b) {
    final km = hav(a.a, a.o, b.a, b.o) * 1.3;
    return Leg([a, b], km, km / 35 * 60, []);
  }

  static Future<Journey> trainRes(Pt o, Pt p, Future<Map<String, dynamic>> Function(String) overpass) async {
    if (hav(o.lat, o.lng, p.lat, p.lng) < 30) throw 'This trip is too short for a train — car, bus or auto is quicker.';
    final r = await Future.wait([station(o.ll, 40000, overpass), station(p.ll, 80000, overpass)]);
    final a = r[0], b = r[1];
    if (a == null) throw 'No railway station found within 40 km of ${o.name}.';
    if (b == null) throw 'No railway station found within 80 km of ${p.name}.';
    final rk = hav(a.a, a.o, b.a, b.o);
    if (rk < 25) throw 'The nearest stations (${a.n}, ${b.n}) are too close together — road is quicker.';
    Leg? l1, l2;
    try {
      l1 = await Routing.legRoute(o.ll, a.ll, 'car');
    } catch (_) {}
    try {
      l2 = await Routing.legRoute(b.ll, p.ll, 'car');
    } catch (_) {}
    final c = modes['train']![2];
    final r1 = l1 ?? straightLeg(o.ll, a.ll), r2 = l2 ?? straightLeg(b.ll, p.ll);
    final rail = rk * 1.25, tm = rail / 45 * 60 + 15, tot = r1.min + tm + r2.min + 20;
    return Journey()
      ..dist = r1.km + rail + r2.km
      ..dur = tot
      ..label = '~${fmt(tot)}'
      ..segs = [
        Seg([o.ll, ...r1.pts, a.ll], '#5f6368'),
        Seg([a.ll, b.ll], c, dash: true),
        Seg([b.ll, ...r2.pts, p.ll], '#5f6368'),
      ]
      ..flow = [
        FlowStep('🚕', 'Taxi, auto or drive to ${a.n}', '${fmt(r1.min)} · ${r1.km.toStringAsFixed(1)} km'),
        FlowStep('🚆', 'Train: ${a.n} → ${b.n}', 'about ${fmt(tm)} · ~${rail.round()} km by rail (estimate)',
            'Check trains & timings', 'https://www.google.com/search?q=${Uri.encodeComponent('trains from ${a.n} to ${b.n}')}'),
        FlowStep('🚕', 'Taxi, auto or local bus from ${b.n} to ${p.name}', '${fmt(r2.min)} · ${r2.km.toStringAsFixed(1)} km'),
        FlowStep('📍', 'Arrive at ${p.name}', 'Total about ${fmt(tot)}, incl. ~20 min at the station'),
      ]
      ..note = 'Train time is estimated from the distance. Check which trains run and their timings before you go.';
  }

  static Future<Journey> busRes(Pt o, Pt p) async {
    if (hav(o.lat, o.lng, p.lat, p.lng) < 8) {
      throw 'This trip is too short for an intercity bus — take an auto or local bus.';
    }
    final l = await Routing.legRoute(o.ll, p.ll, 'car');
    final bm = l.min * 1.35 + 15, c = modes['bus']![2];
    return Journey()
      ..dist = l.km
      ..dur = bm
      ..label = '~${fmt(bm)}'
      ..segs = [Seg([o.ll, ...l.pts, p.ll], c)]
      ..flow = [
        FlowStep('🚏', 'Go to the bus stand in ${o.name}', 'Government and private buses'),
        FlowStep('🚌', 'Bus: ${o.name} → ${p.name}', 'about ${fmt(bm)} · ${l.km.toStringAsFixed(0)} km by road (estimate)',
            'Find buses & book', 'https://www.redbus.in/bus-tickets/${slug(o.name)}-to-${slug(p.name)}'),
        FlowStep('🚶', 'Walk, auto or taxi to ${p.name}', 'from where the bus stops'),
        FlowStep('📍', 'Arrive at ${p.name}', 'Total about ${fmt(bm)}'),
      ]
      ..note = 'Bus time is estimated from the road time plus stops.';
  }
}
