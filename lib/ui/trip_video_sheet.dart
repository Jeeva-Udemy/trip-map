import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/util.dart';
import '../services/auth.dart';
import '../services/net.dart';
import '../services/trip_video.dart';
import '../services/video_access.dart';
import '../services/video_sink.dart';
import '../state/app_state.dart';
import 'common.dart';

String _short(String s) => s.length > 42 ? '${s.substring(0, 41)}…' : s;

/// The trip as the video shows it: journey to the destination (if any), then the places in visiting order.
VTrip? videoTrip(AppState a) {
  final stops = <VStop>[];
  final legs = <List<LL>>[];
  double km = 0, min = 0;
  final d = a.dest, r = a.route;
  final touring = a.start != null && a.order.isNotEmpty;
  if (d != null && r != null && r.pts.length > 1) {
    final from = d.from != null && d.from!.name.isNotEmpty ? d.from!.name : 'Start';
    stops.add(VStop(_short(from), r.pts.first, 0));
    if (touring) {
      // follow the road only until the point where the sightseeing starts
      final s = a.start!.ll;
      var bi = r.pts.length - 1;
      var bd = 1e9;
      for (var i = 0; i < r.pts.length; i++) {
        final dd = havLL(r.pts[i], s);
        if (dd < bd) {
          bd = dd;
          bi = i;
        }
      }
      legs.add(r.pts.sublist(0, bi + 1));
      stops.add(VStop(_short(d.name), s, 1));
    } else {
      legs.add(r.pts);
      stops.add(VStop(_short(d.name), r.pts.last, 2));
    }
    km += r.km;
    min += r.min;
  }
  if (touring) {
    if (stops.isEmpty) stops.add(VStop(_short(a.start!.n), a.start!.ll, 0));
    for (var i = 0; i < a.order.length; i++) {
      final p = a.order[i].p;
      final l = a.tour != null && i < a.tour!.legs.length ? a.tour!.legs[i] : null;
      legs.add(l != null && !l.straight ? l.pts : [i > 0 ? a.order[i - 1].p.ll : a.start!.ll, p.ll]);
      stops.add(VStop(_short(p.n), p.ll, i == a.order.length - 1 ? 2 : 1));
      if (l != null) {
        km += l.straight ? havLL(l.pts.first, l.pts.last) : l.km;
        min += l.min;
      }
    }
  }
  if (stops.length < 2) return null;
  final title = d != null && d.name.isNotEmpty ? 'Trip to ${_short(d.name)}' : 'My trip';
  final places = stops.length - 1;
  final sub = d != null && d.dFrom.isNotEmpty
      ? '${d.dFrom}${d.dTo.isNotEmpty && d.dTo != d.dFrom ? ' – ${d.dTo}' : ''} · $places place${places == 1 ? '' : 's'}'
      : '${stops.first.name} → ${stops.last.name}';
  return VTrip(title, sub, legs, stops, km, min);
}

/// 🎬 button. Guests go to the sign-in page first (then the video screen opens by itself);
/// signed-in users get 1 free video, then need a subscription (or free access from the admin).
Future<void> openTripVideo(BuildContext context) async {
  final t = videoTrip(app);
  if (t == null) {
    app.toast('Plan a trip first (a destination, or a few places to visit), then make its video.');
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
    app.toast(e is String ? e : 'Could not check your video access. Try again.');
    return;
  } finally {
    app.busyOff();
  }
  if (!context.mounted) return;
  if (!st.canMake && !await showVideoPaywall(context, st)) return;
  if (!context.mounted) return;
  showModalBottomSheet(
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
      err = e is String ? e : 'Could not open the payment page.';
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
        app.toast('🎉 Subscription active — enjoy making trip videos!');
        if (mounted) Navigator.pop(context, true);
        return;
      }
      if (!quiet) err = 'We have not received the payment yet. If you paid, wait a minute and tap “I have paid” again.';
    } catch (e) {
      err = e is String ? e : 'Could not check the payment.';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.st;
    return AlertDialog(
      backgroundColor: TG.card,
      title: const Text('🎬 Make more trip videos'),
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
        if (err.isNotEmpty) ...[gap(10), Text(err, style: TextStyle(color: TG.coral, fontSize: 13))],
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
            const Center(child: Text('🎬', style: TextStyle(fontSize: 64))),
            gap(12),
            const Center(
                child: Text('Trip video subscription', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800))),
            gap(16),
            TgCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('₹${st.price}', style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
                mu('for ${st.days} days of unlimited trip videos'),
                gap(10),
                mu('✓ Any length, any shape (Reels, Post, YouTube)'),
                mu('✓ Full HD videos'),
                mu('✓ Share straight to Instagram, WhatsApp and YouTube'),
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
  final o = VOpts();
  Uint8List? preview;
  int _pv = 0; // preview request number (only the latest one is shown)
  Timer? _deb;
  bool busy = false, cancel = false;
  String msg = '';
  double prog = 0;
  String? out; // finished video: file path (phones) or '' (web, downloaded)
  String? err;

  @override
  void initState() {
    super.initState();
    if (widget.trip.km > 900) o.vehicle = 'plane';
    _preview();
  }

  @override
  void dispose() {
    cancel = true;
    _deb?.cancel();
    super.dispose();
  }

  void _set(VoidCallback f) {
    setState(() {
      f();
      out = null;
      err = null;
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
  VTrip _copy(VTrip t) => VTrip(t.title, t.sub, t.legs, [for (final s in t.stops) VStop(s.name, s.p, s.kind)], t.km, t.min);

  /// May this user make a video now? Shows the subscribe dialog when the free video is used.
  Future<bool> _allowed() async {
    var st = VideoAccess.last;
    try {
      if (st == null || !st.canMake) st = await VideoAccess.status();
    } catch (e) {
      setState(() => err = e is String ? e : 'Could not check your video access.');
      return false;
    }
    if (st.canMake) return true;
    if (!mounted) return false;
    final ok = await showVideoPaywall(context, st);
    if (mounted) setState(() {});
    return ok;
  }

  Future<void> _make() async {
    if (!await _allowed() || !mounted) return;
    setState(() {
      busy = true;
      cancel = false;
      out = null;
      err = null;
      msg = 'Getting ready…';
      prog = 0;
    });
    try {
      final v = TripVideo(_copy(widget.trip), o);
      final r = await v.make(
        onProgress: (m, p) {
          if (mounted) {
            setState(() {
              msg = m;
              prog = p;
            });
          }
        },
        cancelled: () => cancel,
      );
      // count it on the server (this uses up the free video)
      try {
        await VideoAccess.used();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        busy = false;
        out = r;
      });
    } on VideoCancelled {
      if (mounted) setState(() => busy = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        err = e is String ? e : 'Could not make the video ($e).';
      });
    }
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
          const Expanded(child: Text('🎬 Trip video', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700))),
          IconButton(
              onPressed: () {
                cancel = true;
                Navigator.pop(context);
              },
              icon: const Icon(Icons.close)),
        ]),
        mu('An animated map of your trip to post on Instagram, WhatsApp Status, YouTube Shorts or Facebook: '
            'the route draws itself as your vehicle travels, each place pops up when you reach it, then the whole trip.'),
        if (VideoAccess.last != null) ...[
          gap(8),
          Text(VideoAccess.last!.label, style: TextStyle(color: TG.ok, fontWeight: FontWeight.w600, fontSize: 13)),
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
        Center(child: mu('${t.title} · ${t.stops.length - 1} place${t.stops.length == 2 ? '' : 's'}', size: 12)),
        _chips<String>('Travel by', o.vehicle, const [('car', '🚗 Car'), ('bike', '🏍️ Bike'), ('plane', '✈️ Plane'), ('walk', '🚶 Walk')],
            (v) => _set(() => o.vehicle = v)),
        _chips<String>('Map', o.map, const [('sat', '🛰️ Satellite'), ('map', '🗺️ Map')], (v) => _set(() => o.map = v)),
        _chips<int>('Length', o.secs, const [(10, '10 s'), (15, '15 s'), (20, '20 s'), (30, '30 s')], (v) => _set(() => o.secs = v)),
        _chips<String>(
            'Shape',
            o.shape,
            const [('portrait', '📱 9:16 Reels / Shorts / Status'), ('square', '⬛ 1:1 Post'), ('landscape', '🖥️ 16:9 YouTube')],
            (v) => _set(() => o.shape = v)),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Full HD (1080p)'),
          subtitle: mu(o.fullHd ? 'Sharper, takes longer to make' : 'HD 720p — quicker to make, fine for social media', size: 12),
          value: o.fullHd,
          onChanged: busy ? null : (v) => _set(() => o.fullHd = v),
        ),
        gap(8),
        if (busy) ...[
          Text(msg, style: const TextStyle(fontWeight: FontWeight.w600)),
          gap(6),
          LinearProgressIndicator(value: prog),
          gap(4),
          mu('${(prog * 100).round()}% · keep the app open until it finishes', size: 12),
          Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: () => setState(() => cancel = true), child: const Text('Cancel'))),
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
                  onPressed: () => sink.share(out!, '${t.title} 🗺️ #TourGuide').catchError((_) {
                        app.toast('Could not open sharing.');
                      }),
                  icon: const Icon(Icons.share),
                  label: const Text('Share / Post')),
              OutlinedButton.icon(
                  onPressed: () async {
                    try {
                      await sink.saveToGallery(out!);
                      app.toast('Saved to your gallery (album "Tour Guide")');
                    } catch (_) {
                      app.toast('Could not save to the gallery — allow Tour Guide to add photos and videos.');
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
