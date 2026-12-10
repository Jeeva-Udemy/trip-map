import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/store.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/geocode.dart';
import '../services/net.dart';
import '../services/routing.dart';
import '../services/trip_video.dart';
import '../services/video_access.dart';
import '../services/video_job.dart';
import '../services/video_sink.dart';
import '../state/app_state.dart';
import 'common.dart';
import 'trip_video_3d_sheet.dart';

String _short(String s) => s.length > 42 ? '${s.substring(0, 41)}…' : s;

/// A name for every place in the video (never an empty label): the saved name, else the planned place's
/// name, else "Place N".
String _placeName(AppState a, String key, String name, int n) {
  if (name.trim().isNotEmpty) return _short(name.trim());
  for (final o in a.order) {
    if (o.p.key == key && o.p.n.trim().isNotEmpty) return _short(o.p.n.trim());
  }
  return 'Place $n';
}

int _nearest(List<LL> pts, LL p, [int from = 0, int? to]) {
  var bi = from;
  var bd = 1e9;
  for (var i = from; i < (to ?? pts.length); i++) {
    final d = havLL(pts[i], p);
    if (d < bd) {
      bd = d;
      bi = i;
    }
  }
  return bi;
}

double _len(List<LL> p) {
  var k = 0.0;
  for (var i = 1; i < p.length; i++) {
    k += havLL(p[i - 1], p[i]);
  }
  return k;
}

/// Where the trip "arrives": the entry point of the destination.
LL _entry(AppState a) => a.start?.ll ?? LL(a.dest!.lat, a.dest!.lng);

/// The road from home to the entry point that was used on the way there.
List<LL> _outbound(AppState a) {
  final d = a.dest!;
  final e = _entry(a);
  if (d.track.length >= 2) {
    // first time the GPS track came close to the entry point (else the closest point)
    for (var i = 0; i < d.track.length; i++) {
      if (havLL(d.track[i], e) < .8) return d.track.sublist(0, i + 1);
    }
    return d.track.sublist(0, _nearest(d.track, e) + 1);
  }
  final r = a.route;
  if (r == null || r.pts.length < 2) return [];
  return r.pts.sublist(0, _nearest(r.pts, e) + 1);
}

/// The trip as the video shows it.
///  - Completed trip with a GPS track: the road you actually travelled, the places you visited on it.
///  - Without a track: the planned road and the visited places (all places when none were marked).
///  - [back]: the road home (null = no way back shown).
VTrip? videoTrip(AppState a, {List<LL>? back}) {
  final d = a.dest;
  if (d == null) return null;
  final stops = <VStop>[];
  final legs = <List<LL>>[];
  double km = 0, min = 0;
  final home = d.from != null && d.from!.name.isNotEmpty ? d.from!.name : 'Start';
  if (d.track.length >= 2) {
    final t = d.track;
    stops.add(VStop(_short(home), t.first, 0));
    // the places you visited, where the track passed them, in the order you passed them
    final hits = <({String n, LL p, int i, int tm})>[];
    for (final e in d.visitedList) {
      final v = e.value, p = LL(v.a, v.o);
      final i = _nearest(t, p);
      if (havLL(t[i], p) <= 2) hits.add((n: _placeName(a, e.key, v.n, hits.length + 1), p: p, i: i, tm: v.t));
    }
    // photo diary: where you took photos on the way
    for (final ph in d.photos) {
      if (ph['lat'] == null || ph['lng'] == null) continue;
      final p = LL(toD(ph['lat']), toD(ph['lng']));
      final i = _nearest(t, p);
      if (havLL(t[i], p) > 2 || hits.any((h) => havLL(h.p, p) < .3)) continue;
      hits.add((n: toS(ph['n']).isNotEmpty ? 'Photo: ${toS(ph['n'])}' : 'Photo stop', p: p, i: i, tm: toI(ph['t'])));
    }
    hits.sort((x, y) => x.i != y.i ? x.i.compareTo(y.i) : x.tm.compareTo(y.tm));
    var last = 0;
    for (final h in hits) {
      if (h.i <= last) continue;
      legs.add(t.sublist(last, h.i + 1));
      stops.add(VStop(h.n, h.p, 1));
      last = h.i;
    }
    if (t.length - 1 > last && havLL(t[last], t.last) > .3) {
      legs.add(t.sublist(last));
      stops.add(VStop(_short(d.name), t.last, 1));
    }
    km = _len(t);
  } else {
    final r = a.route;
    final vis = {for (final e in d.visitedList) e.key};
    final ord = a.order.where((o) => vis.isEmpty || vis.contains(o.p.key)).toList();
    final touring = a.start != null && ord.isNotEmpty;
    // the road up to the entry point is driven through, it is not a stop: it is joined to the leg to the 1st place
    var carry = <LL>[];
    if (r != null && r.pts.length > 1) {
      stops.add(VStop(_short(home), r.pts.first, 0));
      if (touring) {
        carry = _outbound(a);
        km += _len(carry);
      } else {
        legs.add(r.pts);
        stops.add(VStop(_short(d.name), r.pts.last, 1));
        km += r.km;
      }
      min += r.min;
    }
    if ((r == null || r.pts.length < 2) && d.from != null && !touring) {
      // no road saved for this trip yet: still make a video from home to the destination
      stops.add(VStop(_short(home), d.from!.ll, 0));
      stops.add(VStop(_short(d.name), LL(d.lat, d.lng), 1));
      legs.add([d.from!.ll, LL(d.lat, d.lng)]);
      km += havLL(d.from!.ll, LL(d.lat, d.lng));
    }
    if (touring) {
      if (stops.isEmpty) stops.add(VStop(_short(a.start!.n), a.start!.ll, 0));
      var prev = carry.length > 1 ? carry.last : stops.last.p;
      for (final o in ord) {
        final i = a.order.indexOf(o);
        final l = a.tour != null && i >= 0 && i < a.tour!.legs.length && ord.length == a.order.length ? a.tour!.legs[i] : null;
        final seg = l != null && !l.straight ? l.pts : [prev, o.p.ll];
        legs.add(carry.length > 1 ? [...carry, ...seg] : seg);
        carry = <LL>[];
        stops.add(VStop(_placeName(a, o.p.key, o.p.n, stops.length), o.p.ll, 1));
        km += l != null && !l.straight ? l.km : havLL(prev, o.p.ll);
        if (l != null) min += l.min;
        prev = o.p.ll;
      }
    }
  }
  if (back != null && back.length >= 2 && stops.isNotEmpty) {
    legs.add(back);
    stops.add(VStop('🏠 ${_short(home)}', back.last, 2, home: true));
    km += _len(back);
  }
  if (stops.length < 2) return null;
  // the last stop gets the "finish" look
  final ls = stops.removeLast();
  stops.add(VStop(ls.name, ls.p, 2, home: ls.home));
  final title = d.name.isNotEmpty ? 'Trip to ${_short(d.name)}' : 'My trip';
  // same count as the outro and the sheet: the start and the way back home are not places
  final places = stops.where((s) => s.kind != 0 && !s.home).length;
  final sub = d.dFrom.isNotEmpty
      ? '${d.dFrom}${d.dTo.isNotEmpty && d.dTo != d.dFrom ? ' – ${d.dTo}' : ''} · $places place${places == 1 ? '' : 's'}'
      : '${stops.first.name} → ${stops.last.name}';
  return VTrip(title, sub, legs, stops, km, d.track.length >= 2 ? 0 : min);
}

/// Road from [a] to [b] (straight line when no road route can be found).
Future<List<LL>> _road(LL a, LL b) async {
  if (havLL(a, b) < .2) return [a, b];
  try {
    final l = await Routing.routeLegs('car', [a, b]);
    if (l.isNotEmpty && l.first != null && l.first!.pts.length > 1) return l.first!.pts;
  } catch (_) {}
  return [a, b];
}

/// Where the trip ends before going home: the last GPS point, else the last visited / planned place.
LL _tripEnd(VTrip t) => t.stops.last.p;

/// Pop-up before making the video: did you come back on the same road or a different one?
/// Returns the road home (from the end of the trip to home), or null when cancelled.
Future<List<LL>?> askReturn(BuildContext context, AppState a, VTrip out) async {
  final d = a.dest!, home = d.from!;
  final end = _tripEnd(out), homeLL = home.ll;
  final prev = d.ret ?? const {};
  var same = prev['same'] != false && prev['via'] == null && prev['alt'] == null;
  final r = a.route;
  final alts = <(int, RouteAlt)>[
    if (r != null)
      for (var k = 0; k < r.alts.length; k++)
        if (k != r.sel) (k, r.alts[k])
  ];
  int? alt = prev['alt'] is int ? prev['alt'] as int : null;
  final viaCtrl = TextEditingController(text: prev['via'] is Map ? toS(asMap(prev['via'])['name']) : '');
  List<LL>? back;

  Future<String?> build() async {
    final out0 = _outbound(a);
    // same road: from the end of the trip to the entry point, then the way you came, backwards
    Future<List<LL>> sameRoad() async {
      if (out0.length < 2) return _road(end, homeLL);
      final e = out0.last;
      final p = await _road(end, e);
      return [...p, ...out0.reversed.skip(1)];
    }

    if (same) {
      d.ret = {'same': true};
      back = await sameRoad();
      return null;
    }
    final q = viaCtrl.text.trim();
    if (q.isNotEmpty) {
      final old = prev['via'] is Map ? asMap(prev['via']) : null;
      if (old != null && toS(old['name']) == q && prev['pts'] is List) {
        back = ptsFrom(prev['pts']);
        d.ret = Map.of(prev);
        return null;
      }
      if (!Net.online) return 'Finding a different road needs internet.';
      try {
        final g = await Geo.geocode(q, Pt('', (end.a + homeLL.a) / 2, (end.o + homeLL.o) / 2), a.gpsPos);
        final via = Pt(q, g.lat, g.lng);
        final l = await Routing.altRoutes(Pt('End', end.a, end.o), home, [via]);
        if (l.isEmpty || l.first.pts.length < 2) return 'No road found through “$q”. Try a nearby town.';
        back = l.first.pts;
        d.ret = {'via': via.toJson(), 'pts': ptsTo(back!)};
        return null;
      } catch (e) {
        return errMsg(e, 'Could not find “$q”. Check the spelling or leave it empty.');
      }
    }
    if (alt != null && r != null && alt! < r.alts.length) {
      // one of the other routes shown when planning, driven backwards from the entry point
      final ap = r.alts[alt!].pts;
      final e = _entry(a);
      final part = ap.sublist(0, _nearest(ap, e) + 1);
      final p = await _road(end, part.last);
      back = [...p, ...part.reversed.skip(1)];
      d.ret = {'alt': alt};
      return null;
    }
    // "different road" but nothing given: the same road (the return road is optional)
    d.ret = {'same': true};
    back = await sameRoad();
    return null;
  }

  final ok = await uiModal(context,
      title: 'How did you come back?',
      msg: 'The video ends with your way back home to ${home.name}. Did you return on the same road?',
      ok: 'Continue',
      busy: 'Finding the road home…',
      body: StatefulBuilder(
          builder: (ctx, set) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Wrap(spacing: 8, runSpacing: 6, children: [
                  ChoiceChip(avatar: const Icon(Icons.undo, size: 18), label: const Text('Same road back'), selected: same, onSelected: (_) => set(() => same = true)),
                  ChoiceChip(avatar: const Icon(Icons.alt_route, size: 18), label: const Text('A different road'), selected: !same, onSelected: (_) => set(() => same = false)),
                ]),
                gap(10),
                if (!same) ...[
                  if (alts.isNotEmpty) ...[
                    mu('Pick the road you came back on:', size: 12.5),
                    gap(6),
                    Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final x in alts)
                        ChoiceChip(
                          label: Text('${x.$2.via.isNotEmpty ? 'via ${x.$2.via}' : 'Other route'} · ${fmt(x.$2.min)}',
                              style: const TextStyle(fontSize: TS.m)),
                          selected: alt == x.$1 && viaCtrl.text.trim().isEmpty,
                          onSelected: (_) => set(() {
                            alt = x.$1;
                            viaCtrl.clear();
                          }),
                        ),
                    ]),
                    gap(8),
                  ],
                  TextField(
                    controller: viaCtrl,
                    onChanged: (_) => set(() => alt = null),
                    decoration: InputDecoration(
                        labelText: 'Return via (optional)',
                        hintText: 'A town you came back through, e.g. ${alts.isNotEmpty && alts.first.$2.via.isNotEmpty ? alts.first.$2.via.split(',').first : 'Salem'}'),
                  ),
                  gap(6),
                  mu('Optional — leave it empty and the video uses the same road back.', size: 12),
                ],
              ])),
      action: build);
  viaCtrl.dispose();
  if (!ok) return null;
  if (d.ret != null) a.saveTrip(d);
  return back;
}

/// 🎬 button (shown once the trip is completed). Guests go to the sign-in page first (then the
/// video screen opens by itself); signed-in users get 1 free video, then need a subscription.
Future<void> openTripVideo(BuildContext context) async {
  // a video is being made: show it (only one at a time)
  if (VideoJob.i.busy) {
    openVideoJob();
    return;
  }
  final d = app.dest;
  if (d == null || !d.done) {
    app.toast('Finish the trip first (trip bar → Finish, or its menu) — then make its video from the road you travelled.');
    return;
  }
  final out = videoTrip(app);
  if (out == null) {
    app.toast('Nothing to show yet — visit a few places with live navigation on, then finish the trip.');
    return;
  }
  if (!Auth.signedIn) {
    app.pendVideo = true;
    app.loginShown = true;
    app.notify();
    app.toast('Sign in with Google to make trip videos — your first video is free.', ms: 6000);
    return;
  }
  if (!Net.online) {
    app.toast('Making a trip video needs internet.');
    return;
  }
  VideoStatus st;
  app.busyOn();
  try {
    st = await VideoAccess.status();
  } catch (e) {
    app.toast(errMsg(e, 'Could not check your video access. Try again.'));
    return;
  } finally {
    app.busyOff();
  }
  if (!context.mounted) return;
  if (!st.canMake && !await showVideoPaywall(context, st)) return;
  if (!context.mounted) return;
  // the way back home: ask first (skipped when the GPS track already came back home)
  List<LL>? back;
  final homeLL = d.from?.ll;
  final cameBack = homeLL != null && d.track.length >= 2 && havLL(d.track.last, homeLL) < 3 && _len(d.track) > 6;
  if (homeLL != null && !cameBack && havLL(out.stops.last.p, homeLL) > 1) {
    back = await askReturn(context, app, out);
    if (back == null || !context.mounted) return;
  }
  final t = videoTrip(app, back: back) ?? out;
  showModalBottomSheet(useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => FractionallySizedBox(heightFactor: .92, child: TripVideoSheet(trip: t)));
}

/// "Subscribe" dialog. Returns true once the subscription is active.
Future<bool> showVideoPaywall(BuildContext context, VideoStatus st) async =>
    await showDialog<bool>(context: context, builder: (_) => _Paywall(st)) ?? false;

class _Paywall extends StatefulWidget {
  final VideoStatus st;
  const _Paywall(this.st);
  @override
  State<_Paywall> createState() => _PaywallState();
}

class _PaywallState extends State<_Paywall> {
  bool busy = false, opened = false;
  String err = '';
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    // back from the payment page → check straight away
    _life = AppLifecycleListener(onResume: () {
      if (opened && !busy) _check(quiet: true);
    });
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _pay() async {
    if (!kPaymentsLive || !widget.st.payOn) {
      // payments not live yet: show the placeholder page
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => _PayComingSoon(widget.st)));
      return;
    }
    setState(() {
      busy = true;
      err = '';
    });
    try {
      final u = await VideoAccess.payUrl();
      await openUrl(u);
      opened = true;
    } catch (e) {
      err = errMsg(e, 'Could not open the payment page.');
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> _check({bool quiet = false}) async {
    setState(() {
      busy = true;
      err = '';
    });
    try {
      final s = await VideoAccess.status();
      if (s.canMake) {
        app.toast('Subscription active — enjoy making trip videos!');
        if (mounted) Navigator.pop(context, true);
        return;
      }
      if (!quiet) err = 'We have not received the payment yet. If you paid, wait a minute and tap “I have paid” again.';
    } catch (e) {
      err = errMsg(e, 'Could not check the payment.');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.st;
    return AlertDialog(
      backgroundColor: TG.card,
      title: const Text('Make more trip videos'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        mu('You have used your free trip video.'),
        gap(12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(14), border: Border.all(color: TG.bd)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('₹${s.price}', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
            mu('for ${s.days} days of unlimited trip videos'),
            gap(6),
            mu('Pay with UPI, card or net banking (Razorpay). It does not renew by itself.', size: 12),
          ]),
        ),
        if (opened) ...[gap(10), mu('Finish the payment on the page that opened, then come back here.', size: 12.5)],
        if (err.isNotEmpty) ...[gap(10), Text(err, style: TextStyle(color: TG.coral, fontSize: TS.m))],
      ]),
      actions: [
        TextButton(onPressed: busy ? null : () => Navigator.pop(context, false), child: const Text('Not now')),
        if (opened) OutlinedButton(onPressed: busy ? null : _check, child: const Text('I have paid')),
        FilledButton(
            onPressed: busy ? null : _pay,
            child: busy ? spin(16) : Text(opened ? 'Open payment again' : 'Subscribe ₹${s.price}')),
      ],
    );
  }
}

/// Placeholder shown by "Subscribe" until real payments are switched on (kPaymentsLive).
class _PayComingSoon extends StatelessWidget {
  final VideoStatus st;
  const _PayComingSoon(this.st);

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: TG.bg,
        appBar: AppBar(backgroundColor: TG.card, title: const Text('Subscribe')),
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(20), children: [
            Center(child: Icon(Icons.movie_creation_outlined, size: 64, color: TG.mk)),
            gap(12),
            const Center(
                child: Text('Trip video subscription', style: TextStyle(fontSize: TS.xxl, fontWeight: FontWeight.w800))),
            gap(16),
            TgCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('₹${st.price}', style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
                mu('for ${st.days} days of unlimited trip videos'),
                gap(10),
                iconText(Icons.check, 'Any length, any shape (Reels, Post, YouTube)', size: TS.m),
                iconText(Icons.check, 'Full HD videos', size: TS.m),
                iconText(Icons.check, 'Share straight to Instagram, WhatsApp and YouTube', size: TS.m),
              ]),
            ),
            gap(16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(14), border: Border.all(color: TG.bd)),
              child: Row(children: [
                Icon(Icons.schedule, color: TG.rt),
                gap(10),
                const Expanded(
                    child: Text('Online payment is coming soon. You will be able to subscribe here with UPI, card or net banking.',
                        style: TextStyle(fontWeight: FontWeight.w600))),
              ]),
            ),
            gap(20),
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('OK, go back')),
          ]),
        ),
      );
}

class TripVideoSheet extends StatefulWidget {
  final VTrip trip;
  const TripVideoSheet({super.key, required this.trip});
  @override
  State<TripVideoSheet> createState() => _TripVideoSheetState();
}

class _TripVideoSheetState extends State<TripVideoSheet> {
  late VOpts o;
  Uint8List? preview;
  int _pv = 0; // preview request number (only the latest one is shown)
  Timer? _deb;
  String? _err; // a problem before the video started (access check)
  final j = VideoJob.i;

  /// This screen shows the video being made (or just made) — else it is a fresh screen for a new video.
  bool get _mine => j.mine('map', widget.trip);
  bool get busy => j.busy;
  String? get out => _mine ? j.out : null;
  VideoTicket? get _outTk => _mine ? j.outTk : null;
  String? get err => _err ?? (_mine ? j.err : null);

  @override
  void initState() {
    super.initState();
    // reopened while its video is being made: show that video's options
    o = _mine && j.opts != null ? j.opts! : VOpts();
    if (!_mine && widget.trip.km > 900) o.vehicle = 'plane';
    j.attach();
    j.addListener(_onJob);
    _preview();
  }

  void _onJob() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _deb?.cancel();
    j.removeListener(_onJob);
    // closed or dragged away while making: it carries on (the pill on the map opens it again)
    if (_mine && j.busy) {
      Future.microtask(() => app.toast('Your trip video is still being made — tap “Making trip video” on the map to see it.', ms: 6000));
    }
    j.detach();
    super.dispose();
  }

  void _set(VoidCallback f) {
    setState(() {
      f();
      _err = null;
      if (_mine) j.clear();
    });
    _deb?.cancel();
    _deb = Timer(const Duration(milliseconds: 350), _preview);
  }

  Future<void> _preview() async {
    final n = ++_pv;
    try {
      // a smaller picture is enough for the preview
      final po = VOpts()
        ..vehicle = o.vehicle
        ..map = o.map
        ..secs = o.secs
        ..shape = o.shape;
      final v = TripVideo(_copy(widget.trip), po);
      final b = await v.poster(v.tIntro + v.tTravel * .45, () => n != _pv || !mounted);
      if (!mounted || n != _pv || b == null) return;
      setState(() => preview = b);
    } catch (_) {}
  }

  /// Each TripVideo writes positions into the stops, so give it its own copy.
  VTrip _copy(VTrip t) =>
      VTrip(t.title, t.sub, t.legs, [for (final s in t.stops) VStop(s.name, s.p, s.kind, home: s.home)], t.km, t.min);

  /// May this user make a video now? Shows the subscribe dialog when the free video is used.
  Future<bool> _allowed() async {
    var st = VideoAccess.last;
    try {
      if (st == null || !st.canMake) st = await VideoAccess.status();
    } catch (e) {
      setState(() => _err = errMsg(e, 'Could not check your video access.'));
      return false;
    }
    if (st.canMake) return true;
    if (!mounted) return false;
    final ok = await showVideoPaywall(context, st);
    if (mounted) setState(() {});
    return ok;
  }

  Future<void> _make() async {
    if (j.busy) return;
    if (!await _allowed() || !mounted) return;
    // counted on the server BEFORE the video is made (a ticket left from a failed / cancelled video is reused)
    var tk = j.tk;
    if (tk == null || !tk.valid) {
      try {
        tk = await VideoAccess.start();
      } catch (e) {
        if (mounted) setState(() => _err = errMsg(e, 'Could not check your video access.'));
        return;
      }
      if (!mounted) return;
    }
    setState(() => _err = null);
    final trip = widget.trip, opts = o;
    // runs outside this screen: closing it does not stop the video
    j.run(
      kind: 'map',
      trip: trip,
      opts: opts,
      ticket: tk,
      make: (onProgress, cancelled) async {
        final v = TripVideo(_copy(trip), opts);
        return (out: await v.make(onProgress: onProgress, cancelled: cancelled), found: '');
      },
      onDone: videoDoneToast,
    );
  }

  Widget _chips<T>(String label, T v, List<(T, String)> items, void Function(T) on) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          gap(6),
          Wrap(spacing: 8, runSpacing: 6, children: [
            for (final it in items)
              ChoiceChip(
                label: Text(it.$2),
                selected: it.$1 == v,
                onSelected: busy ? null : (_) => on(it.$1),
              )
          ]),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final t = widget.trip;
    final (w, h) = o.size();
    final sink = createSink();
    return SafeArea(
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        Row(children: [
          Icon(Icons.movie_creation_outlined, color: TG.mk),
        gap(10),
        const Expanded(child: Text('Trip video', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
          IconButton(tooltip: busy ? 'Hide (the video keeps being made)' : 'Close',
              onPressed: () => Navigator.pop(context),
              icon: Icon(busy ? Icons.keyboard_arrow_down : Icons.close)),
        ]),
        mu('An animated map of your trip to post on Instagram, WhatsApp Status, YouTube Shorts or Facebook: '
            'the route draws itself as your vehicle travels, each place pops up when you reach it, then the whole trip.'),
        if (VideoAccess.last != null) ...[
          gap(8),
          Text(VideoAccess.last!.label, style: TextStyle(color: TG.ok, fontWeight: FontWeight.w600, fontSize: TS.m)),
        ],
        gap(12),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 300),
            child: AspectRatio(
              aspectRatio: w / h,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: preview == null
                    ? Container(color: TG.soft, child: Center(child: spin(20)))
                    : Image.memory(preview!, fit: BoxFit.cover, gaplessPlayback: true),
              ),
            ),
          ),
        ),
        gap(6),
        Center(child: mu('${t.title} · ${t.places} place${t.places == 1 ? '' : 's'}', size: 12)),
        _chips<String>('Travel by', o.vehicle, const [('car', 'Car'), ('bike', 'Bike'), ('plane', 'Plane'), ('walk', 'Walk')],
            (v) => _set(() => o.vehicle = v)),
        _chips<String>('Map', o.map, const [('sat', 'Satellite'), ('map', 'Map')], (v) => _set(() => o.map = v)),
        _chips<int>('Length', o.secs, const [(10, '10 s'), (15, '15 s'), (20, '20 s'), (30, '30 s')], (v) => _set(() => o.secs = v)),
        _chips<String>(
            'Shape',
            o.shape,
            const [('portrait', '9:16 Reels / Shorts / Status'), ('square', '1:1 Post'), ('landscape', '16:9 YouTube')],
            (v) => _set(() => o.shape = v)),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Full HD (1080p)'),
          subtitle: mu(o.fullHd ? 'Sharper, takes longer to make' : 'HD 720p — quicker to make, fine for social media', size: 12),
          value: o.fullHd,
          onChanged: busy ? null : (v) => _set(() => o.fullHd = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Music & sound effects'),
          subtitle: mu(o.sound ? 'Soft music, a whoosh on camera moves, a pop at each place' : 'Silent video', size: 12),
          value: o.sound,
          onChanged: busy ? null : (v) => setState(() => o.sound = v),
        ),
        gap(8),
        if (busy && !_mine) ...[
          const OtherVideoBusy(),
        ] else if (busy) ...[
          const VideoProgress(),
        ] else if (out != null) ...[
          Row(children: [
            Icon(Icons.check_circle, color: TG.ok),
            gap(8),
            Expanded(
                child: Text(sink.isWeb ? 'Video downloaded — find it in your Downloads folder.' : 'Your video is ready!',
                    style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
          gap(10),
          if (!sink.isWeb)
            Wrap(spacing: 10, runSpacing: 8, children: [
              FilledButton.icon(
                  onPressed: _outTk == null
                      ? null
                      : () => sink.share(out!, '${t.title} 🗺️ #TourGuide').catchError((_) {
                            app.toast('Could not open sharing.');
                          }),
                  icon: const Icon(Icons.share),
                  label: const Text('Share / Post')),
              OutlinedButton.icon(
                  onPressed: _outTk == null
                      ? null
                      : () async {
                    try {
                      // our pop-up before the phone asks for gallery access (the first time)
                      if (Store.ls('galAsked') == null) {
                        if (!await app.ask('🖼️', 'Allow access to your gallery',
                            'Tour Guide needs access to your photos and videos to save the trip video in the album “Tour Guide”.')) {
                          return;
                        }
                        Store.lsSet('galAsked', 1);
                      }
                      await sink.saveToGallery(out!);
                      app.toast('Saved to your gallery (album "Tour Guide")');
                    } catch (_) {
                      await app.ask('🔒', 'Could not save the video',
                          'Tour Guide is not allowed to add photos and videos. Allow it in Settings → Permissions → Photos and videos, or use Share / Post instead.',
                          ok: 'OK', cancel: null);
                    }
                  },
                  icon: const Icon(Icons.download),
                  label: const Text('Save to gallery')),
            ]),
          gap(8),
          TextButton(
              onPressed: _make,
              child: Text(VideoAccess.last?.canMake == false ? 'Make another (subscription)' : 'Make it again')),
        ] else ...[
          if (err != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(err!, style: TextStyle(color: TG.coral))),
          FilledButton.icon(
              onPressed: _make, icon: const Icon(Icons.movie_creation_outlined), label: Text('Create ${o.secs}-second video')),
          gap(6),
          mu('Needs internet for the map pictures. Takes about ${o.fullHd ? '1–3' : '½–2'} minutes.', size: 12),
        ],
      ]),
    );
  }
}


// ---------------- the video being made in the background ----------------

/// The video finished while its screen was closed: say so (the pill on the map also shows it).
void videoDoneToast(bool ok, String? err) {
  app.toast(ok ? '🎬 Your trip video is ready!' : '⚠️ The trip video could not be made${err != null ? ': $err' : '.'}',
      btn: 'View', fn: openVideoJob, ms: 10000);
}

/// Open the screen of the video being made (or just made): from the pill, the "ready" message or the menu.
void openVideoJob() {
  final j = VideoJob.i, t = j.trip;
  final c = navKey.currentState?.overlay?.context;
  if (t == null || c == null || j.viewers > 0) return;
  showModalBottomSheet(
      useSafeArea: true,
      context: c,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => FractionallySizedBox(
          heightFactor: .92, child: j.kind == '3d' ? TripVideo3DSheet(trip: t) : TripVideoSheet(trip: t)));
}

/// Progress of the video being made, with Cancel (on the video screens).
class VideoProgress extends StatelessWidget {
  const VideoProgress({super.key});
  @override
  Widget build(BuildContext context) {
    final j = VideoJob.i;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(j.msg, style: const TextStyle(fontWeight: FontWeight.w600)),
      gap(6),
      LinearProgressIndicator(value: j.prog),
      gap(4),
      mu('${(j.prog * 100).round()}% · you can close this screen — the video keeps being made while Tour Guide is open, '
          'and the app tells you when it is ready.',
          size: 12),
      Align(
          alignment: Alignment.centerRight,
          child: TextButton(onPressed: j.cancelled ? null : j.cancel, child: const Text('Cancel'))),
    ]);
  }
}

/// A video screen opened while another video (the other kind) is being made.
class OtherVideoBusy extends StatelessWidget {
  const OtherVideoBusy({super.key});
  @override
  Widget build(BuildContext context) {
    final j = VideoJob.i;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      mu('Another trip video is being made (${(j.prog * 100).round()}%). You can make this one when it is done.'),
      gap(6),
      OutlinedButton.icon(
          onPressed: () {
            Navigator.pop(context);
            WidgetsBinding.instance.addPostFrameCallback((_) => openVideoJob());
          },
          icon: const Icon(Icons.visibility_outlined),
          label: const Text('See that video')),
    ]);
  }
}

/// The small "Making trip video 42%" / "Trip video ready" pill on the app while its screen is closed.
class VideoJobPill extends StatelessWidget {
  const VideoJobPill({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: VideoJob.i,
        builder: (context, _) {
          final j = VideoJob.i;
          if (!j.active || j.viewers > 0 || j.trip == null) return const SizedBox.shrink();
          final failed = !j.busy && (j.err != null || j.out == null);
          final Widget lead = j.busy
              ? SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                      value: j.prog > 0 ? j.prog : null, strokeWidth: 3, backgroundColor: Colors.white24, color: Colors.white))
              : Icon(failed ? Icons.error_outline : Icons.check_circle, color: Colors.white, size: 22);
          final text = j.busy
              ? 'Making trip video · ${(j.prog * 100).round()}%'
              : failed
                  ? 'Trip video failed'
                  : 'Trip video ready';
          return Align(
            alignment: const Alignment(-1, .35),
            child: Padding(
              padding: const EdgeInsets.only(left: 10),
              child: Material(
                color: j.busy ? TG.rt : (failed ? TG.coral : TG.ok),
                borderRadius: BorderRadius.circular(24),
                elevation: 6,
                child: InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: openVideoJob,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(10, 8, j.busy ? 14 : 4, 8),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      lead,
                      gap(8),
                      Text(text, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: TS.m)),
                      if (!j.busy) ...[
                        gap(6),
                        const Text('View', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: TS.m)),
                        IconButton(
                          tooltip: 'Dismiss',
                          visualDensity: VisualDensity.compact,
                          onPressed: j.clear,
                          icon: const Icon(Icons.close, color: Colors.white, size: 18),
                        ),
                      ],
                    ]),
                  ),
                ),
              ),
            ),
          );
        },
      );
}
