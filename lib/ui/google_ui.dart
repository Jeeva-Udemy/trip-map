import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart';
import '../services/details.dart';
import '../services/google_map.dart';
import '../services/net.dart';
import '../services/routing.dart';
import 'common.dart';

// Google's search, place details and routes: for admins, while the Google map is on.
// They are only shown. Google's terms don't allow storing them, so nothing here goes into trips, recent searches,
// the place database, offline copies, or spoken navigation.

/// Google asks for these exact words next to its data.
Widget googleMark() =>
    Text('Google Maps', softWrap: false, style: TextStyle(fontSize: 12, color: TG.light ? const Color(0xFF5E5E5E) : Colors.white));

class GPhoto {
  final String n, by, url;
  const GPhoto(this.n, this.by, this.url);
}

class GPlace {
  final String id, name, address, type, phone, web, url;
  final double lat, lng, rating;
  final int count;
  final bool? open;
  final List<String> hours;
  final List<GPhoto> photos;
  GPlace(Map<String, dynamic> j)
      : id = toS(j['id']),
        name = toS(j['name']),
        address = toS(j['address']),
        type = toS(j['type']),
        phone = toS(j['phone']),
        web = toS(j['web']),
        url = toS(j['url']),
        lat = toD(j['lat'], double.nan),
        lng = toD(j['lng'], double.nan),
        rating = toD(j['rating']),
        count = toI(j['count']),
        open = j['open'] is bool ? j['open'] as bool : null,
        hours = asList(j['hours']).map(toS).toList(),
        photos = asList(j['photos']).map(asMap).map((p) => GPhoto(toS(p['n']), toS(p['by']), toS(p['url']))).toList();
}

// ---------------------------------------------------------------- one place
/// Rating, opening hours, phone, website and photos of a place, from Google.
class GoogleCard extends StatelessWidget {
  final GPlace p;
  const GoogleCard(this.p, {super.key});

  // (Image.network keeps pictures in memory only, not on the phone)
  Widget _img(GPhoto x, int w, {BoxFit fit = BoxFit.cover}) => Image.network(GMap.photoUrl(x.n, w),
      fit: fit, gaplessPlayback: true, errorBuilder: (_, __, ___) => Center(child: Icon(Icons.image_not_supported_outlined, color: TG.mu)));

  void _photo(BuildContext context, GPhoto x) => showDialog<void>(
      context: context,
      builder: (_) => Dialog(
          insetPadding: const EdgeInsets.all(10),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: InteractiveViewer(child: _img(x, 600, fit: BoxFit.contain))),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
              child: Row(children: [
                Expanded(child: mu(x.by.isEmpty ? 'Photo' : 'Photo: ${x.by}', size: TS.s)),
                if (x.url.isNotEmpty) TextButton(onPressed: () => openUrl(x.url), child: const Text('View on Google Maps')),
              ]),
            ),
          ])));

  @override
  Widget build(BuildContext context) {
    Widget line(IconData ic, String t, {VoidCallback? on}) => InkWell(
          onTap: on,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(ic, size: 18, color: on == null ? TG.mu : TG.rt),
              gap(8),
              Expanded(child: Text(t, style: TextStyle(fontSize: TS.m, color: on == null ? null : TG.rt))),
            ]),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        if (p.rating > 0) ...[
          const Icon(Icons.star, size: 18, color: TG.warn),
          gap(4),
          Text(p.rating.toStringAsFixed(1), style: const TextStyle(fontWeight: FontWeight.w700)),
          gap(4),
          mu('(${p.count})'),
          gap(8),
        ],
        Expanded(child: mu(p.type, maxLines: 1)),
        googleMark(),
      ]),
      if (p.photos.isNotEmpty) ...[
        gap(8),
        SizedBox(
          height: 120,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final x in p.photos)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () => _photo(context, x),
                  child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      // the same size as the large view, so opening a photo doesn't count as another one
                      child: Container(width: 160, height: 120, color: TG.soft, child: _img(x, 600))),
                ),
              ),
          ]),
        ),
      ],
      gap(6),
      if (p.address.isNotEmpty) line(Icons.location_on_outlined, p.address),
      if (p.open != null || p.hours.isNotEmpty)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          dense: true,
          shape: const Border(),
          leading: Icon(Icons.schedule, size: 18, color: TG.mu),
          title: Text(p.open == null ? 'Opening hours' : (p.open! ? 'Open now' : 'Closed now'),
              style: TextStyle(fontSize: TS.m, color: p.open == null ? null : (p.open! ? TG.ok : TG.bad))),
          children: [
            for (final h in p.hours) Align(alignment: Alignment.centerLeft, child: mu(h)),
          ],
        ),
      if (p.phone.isNotEmpty)
        line(Icons.call_outlined, p.phone, on: () => openUrl('tel:${p.phone.replaceAll(RegExp(r'[^\d+]'), '')}')),
      if (p.web.isNotEmpty) line(Icons.language, Uri.tryParse(p.web)?.host ?? p.web, on: () => openUrl(p.web)),
      if (p.url.isNotEmpty) line(Icons.open_in_new, 'Ratings and reviews on Google Maps', on: () => openUrl(p.url)),
    ]);
  }
}

/// In the place details of a trip: Google's information, loaded only when asked (every look counts).
class GooglePlaceBox extends StatefulWidget {
  final Place p;
  GooglePlaceBox(this.p) : super(key: ValueKey('g:${p.key}'));
  @override
  State<GooglePlaceBox> createState() => _GooglePlaceBoxState();
}

class _GooglePlaceBoxState extends State<GooglePlaceBox> {
  GPlace? g;
  bool busy = false;
  String msg = '';

  Future<void> _load() async {
    setState(() {
      busy = true;
      msg = '';
    });
    try {
      final j = await GMap.data('place', {'q': widget.p.n, 'at': '${widget.p.a},${widget.p.o}'});
      if (!mounted) return;
      setState(() {
        if (j['place'] is Map) {
          g = GPlace(asMap(j['place']));
        } else {
          msg = 'Google has no place with this name here.';
        }
      });
    } catch (e) {
      if (mounted) setState(() => msg = errMsg(e, 'Google did not answer. Try again.'));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!GMap.on) return const SizedBox.shrink();
    final x = g;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: TG.bd)),
      child: x != null
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(x.name, style: const TextStyle(fontWeight: FontWeight.w700)),
              gap(4),
              GoogleCard(x),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: mu('Rating, hours and photos')),
                googleMark(),
              ]),
              gap(6),
              if (busy)
                spin()
              else
                OutlinedButton.icon(onPressed: _load, icon: const Icon(Icons.travel_explore, size: 18), label: const Text('Show')),
              if (msg.isNotEmpty) ...[gap(6), mu(msg)],
            ]),
    );
  }
}

/// A Google suggestion tapped in the search box: what Google knows about it, see it on the map, or use its name in
/// the app's own search ([onUse]), which finds the place in our sources and plans the trip.
void openGooglePlace(BuildContext context, GSug s, String session, {required VoidCallback onUse}) {
  showAppSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => FractionallySizedBox(heightFactor: .75, child: _GoogleSheet(s, session, onUse)));
}

class _GoogleSheet extends StatefulWidget {
  final GSug s;
  final String session;
  final VoidCallback onUse;
  const _GoogleSheet(this.s, this.session, this.onUse);
  @override
  State<_GoogleSheet> createState() => _GoogleSheetState();
}

class _GoogleSheetState extends State<_GoogleSheet> {
  late final Future<GPlace> f = GMap.data('place', {'id': widget.s.id, 's': widget.session}).then((j) => GPlace(asMap(j['place'])));

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        sheetHead(context, widget.s.n, icon: Icons.place_outlined),
        Expanded(
          child: ListenableBuilder(
            listenable: Net.ttChanged, // the Google map went off: its data may not be shown any more
            builder: (context, _) => !GMap.on
                ? Padding(padding: const EdgeInsets.all(16), child: mu('The Google map is off.'))
                : FutureBuilder<GPlace>(
                    future: f,
                    builder: (context, snap) {
                      final p = snap.data;
                      return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), children: [
                        Wrap(spacing: 8, runSpacing: 6, children: [
                          FilledButton.icon(
                              onPressed: () {
                                Navigator.pop(context);
                                widget.onUse();
                              },
                              icon: const Icon(Icons.search, size: 18),
                              label: const Text('Use this place')),
                          if (p != null && isFin(p.lat) && isFin(p.lng))
                            OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.pop(context);
                                  app.focusOn(p.lat, p.lng);
                                },
                                icon: const Icon(Icons.map_outlined, size: 18),
                                label: const Text('Show on map')),
                        ]),
                        gap(12),
                        if (p != null)
                          GoogleCard(p)
                        else if (snap.hasError)
                          mu(errMsg(snap.error, 'Google did not answer. Try again.'))
                        else
                          const Skel(3),
                        gap(10),
                        mu('“Use this place” looks the name up in the app’s own places, because Google’s can’t be saved in a trip.',
                            size: TS.s),
                      ]);
                    },
                  ),
          ),
        ),
      ]);
}

// ---------------------------------------------------------------- routes
class GRoute {
  final double min, free, km;
  final String via;
  final List<String> warn;
  final List<LL> pts;
  GRoute(Map<String, dynamic> j)
      : min = toD(j['min']),
        free = toD(j['free']),
        km = toD(j['km']),
        via = toS(j['via']),
        warn = asList(j['warn']).map(toS).toList(),
        pts = asList(j['pts']).map(asList).where((q) => q.length > 1).map((q) => LL(toD(q[0]), toD(q[1]))).toList();
  double get delay => min - free;
}

/// Google's routes for the open trip. Kept in memory for a few minutes, one of them drawn on the map at a time.
class GRoutes {
  static String _key = '';
  static int _t = 0;
  static List<GRoute>? list;
  static bool busy = false;
  static String msg = '';
  static Seg? _seg;

  static String _of(Trip d, String mode) =>
      '$mode|${d.from!.lat},${d.from!.lng}|${d.lat},${d.lng}|${d.stops.map((s) => '${s.lat},${s.lng}').join(';')}|${Routing.avoidSig()}';

  /// The list belongs to this trip, mode and road options (and isn't old: traffic changes).
  static bool isFor(Trip d, String mode) => _key == _of(d, mode) && nowMs() - _t < 600000;

  static Future<void> load(Trip d, String mode) async {
    hide();
    final k = _key = _of(d, mode);
    _t = nowMs();
    list = null;
    msg = '';
    busy = true;
    app.notify();
    try {
      final j = await GMap.data('routes', {
        'from': '${d.from!.lat},${d.from!.lng}',
        'to': '${d.lat},${d.lng}',
        if (d.stops.isNotEmpty) 'via': d.stops.map((s) => '${s.lat},${s.lng}').join(';'),
        'm': mode,
        'avoid': Routing.avoidSig(),
      });
      if (k != _key) return;
      final l = asList(j['routes']).map(asMap).map(GRoute.new).where((r) => r.pts.length > 1).toList();
      if (l.isEmpty) {
        msg = 'Google found no route.';
      } else {
        list = l;
      }
    } catch (e) {
      if (k == _key) msg = errMsg(e, 'Google did not answer. Try again.');
    } finally {
      if (k == _key) {
        busy = false;
        app.notify();
      }
    }
  }

  static bool isShown(GRoute r) => _seg != null && identical(_seg!.pts, r.pts) && app.legs.contains(_seg);

  /// Draws one on the map (over the app's own route, which stays the trip's route); tapped again: takes it off.
  static void toggle(GRoute r) {
    if (isShown(r)) {
      hide();
      app.notify();
      return;
    }
    final s = _seg = Seg(r.pts, '#7b1fa2');
    app.legs = [s];
    app.fitSegs();
    app.sheet('half');
    app.notify();
  }

  /// Takes Google's route off the map (also when the map is no longer Google's).
  static void hide() {
    final s = _seg;
    _seg = null;
    if (s != null && app.legs.contains(s)) app.legs = [];
  }

  /// The map is no longer Google's: its routes may not be on it.
  static void mapGone() {
    if (_key.isEmpty) return;
    hide();
    _key = '';
    list = null;
    busy = false;
    msg = '';
  }
}

/// Under the route options (car, two-wheeler): the same trip by Google, to compare.
class GoogleRoutesBox extends StatelessWidget {
  final String mode; // car | bike
  const GoogleRoutesBox(this.mode, {super.key});
  // (listens itself: it is a const widget, so its parent's redraw skips it)
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: app, builder: (context, _) => _box());

  Widget _box() {
    final d = app.dest;
    if (!GMap.on || d == null || d.from == null) return const SizedBox.shrink();
    final mine = GRoutes.isFor(d, mode), l = mine ? GRoutes.list : null;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: TG.bd)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(mode == 'bike' ? 'Two-wheeler routes' : 'Routes to compare', style: const TextStyle(fontWeight: FontWeight.w700))),
          googleMark(),
        ]),
        gap(6),
        if (mine && GRoutes.busy)
          Row(children: [spin(), gap(8), mu('Asking Google…')])
        else if (l != null) ...[
          for (final r in l) _row(r),
          mu('Tap one to see it on the map. The trip and voice navigation keep using the app’s own route.', size: TS.s),
          TextButton.icon(onPressed: () => GRoutes.load(d, mode), icon: const Icon(Icons.refresh, size: 18), label: const Text('Refresh')),
        ] else ...[
          OutlinedButton.icon(
              onPressed: () => GRoutes.load(d, mode),
              icon: const Icon(Icons.alt_route, size: 18),
              label: const Text('Show routes with live traffic')),
          if (mine && GRoutes.msg.isNotEmpty) ...[gap(6), mu(GRoutes.msg)],
        ],
      ]),
    );
  }

  Widget _row(GRoute r) {
    final sel = GRoutes.isShown(r);
    final jam = r.delay.round();
    return InkWell(
      onTap: () => GRoutes.toggle(r),
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: sel ? const Color(0xFF7B1FA2) : TG.bd, width: sel ? 2 : 1)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(fmt(r.min), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: TS.l)),
            gap(8),
            Expanded(child: mu('${r.km.toStringAsFixed(1)} km${r.via.isNotEmpty ? ' · via ${r.via}' : ''}', size: TS.s, maxLines: 2)),
          ]),
          Text(jam < 1 ? 'No traffic delays' : '+${fmt(r.delay)} traffic',
              style: TextStyle(fontSize: TS.s, color: jam >= 15 ? TG.bad : (jam >= 5 ? TG.warn : TG.ok))),
          for (final w in r.warn) mu(w, size: TS.s),
        ]),
      ),
    );
  }
}
