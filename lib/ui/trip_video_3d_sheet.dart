import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/store.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/net.dart';
import '../services/trip_video.dart';
import '../services/video_access.dart';
import '../services/video_job.dart';
import '../services/video_sink.dart';
import 'common.dart';
import 'trip_video_sheet.dart';

/// Set when a guest taps "3D view": after signing in, the 3D video screen opens (not the normal one).
bool pendVideo3d = false;

double _len(List<LL> p) {
  var k = 0.0;
  for (var i = 1; i < p.length; i++) {
    k += havLL(p[i - 1], p[i]);
  }
  return k;
}

/// 🧭 "3D view" button: same rules as the normal trip video — finished trip, signed in (guests go to the
/// sign-in page first), 1 free video per account, then the subscription (the same paywall).
Future<void> openTripVideo3D(BuildContext context) async {
  // a video is being made: show it (only one at a time)
  if (VideoJob.i.busy) {
    openVideoJob();
    return;
  }
  final d = app.dest;
  if (d == null || !d.done) {
    app.toast('Finish the trip first (trip bar → Finish, or its menu) — then make its 3D video from the road you travelled.');
    return;
  }
  final out = videoTrip(app);
  if (out == null) {
    app.toast('Nothing to show yet — visit a few places with live navigation on, then finish the trip.');
    return;
  }
  if (!Auth.signedIn) {
    app.pendVideo = true;
    pendVideo3d = true;
    app.loginShown = true;
    app.notify();
    app.toast('Sign in with Google to make trip videos — your first video is free.', ms: 6000);
    return;
  }
  if (!Net.online) {
    app.toast('Making a 3D trip video needs internet.');
    return;
  }
  VideoStatus st;
  app.busyOn('video');
  try {
    st = await VideoAccess.status();
  } catch (e) {
    app.toast(errMsg(e, 'Could not check your video access. Try again.'));
    return;
  } finally {
    app.busyOff('video');
  }
  if (!context.mounted) return;
  if (!st.canMake && !await showVideoPaywall(context, st)) return;
  if (!context.mounted) return;
  // the way back home: same question as the normal video
  List<LL>? back;
  final homeLL = d.from?.ll;
  final cameBack = homeLL != null && d.track.length >= 2 && havLL(d.track.last, homeLL) < 3 && _len(d.track) > 6;
  if (homeLL != null && !cameBack && havLL(out.stops.last.p, homeLL) > 1) {
    back = await askReturn(context, app, out);
    if (back == null || !context.mounted) return;
  }
  final t = videoTrip(app, back: back) ?? out;
  showAppSheet(useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => FractionallySizedBox(heightFactor: .92, child: TripVideo3DSheet(trip: t)));
}

class TripVideo3DSheet extends StatefulWidget {
  final VTrip trip;
  const TripVideo3DSheet({super.key, required this.trip});
  @override
  State<TripVideo3DSheet> createState() => _TripVideo3DSheetState();
}

class _TripVideo3DSheetState extends State<TripVideo3DSheet> {
  late VOpts o;
  Uint8List? preview;
  int _pv = 0;
  Timer? _deb;
  String? _err; // a problem before the video started (access check)
  final j = VideoJob.i;

  /// This screen shows the video being made (or just made) — else it is a fresh screen for a new video.
  bool get _mine => j.mine('3d', widget.trip);
  bool get busy => j.busy;
  String? get out => _mine ? j.out : null;
  VideoTicket? get _outTk => _mine ? j.outTk : null;
  String? get err => _err ?? (_mine ? j.err : null);
  String get found => _mine ? j.found : ''; // "Street views found for 7 of 9 places"

  @override
  void initState() {
    super.initState();
    o = _mine && j.opts != null ? j.opts! : (VOpts()..secs = 30);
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
    if (_mine && j.busy) {
      Future.microtask(() => app.toast('Your 3D video is still being made — tap “Making trip video” on the map to see it.', ms: 6000));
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

  VTrip _copy(VTrip t) =>
      VTrip(t.title, t.sub, t.legs, [for (final s in t.stops) VStop(s.name, s.p, s.kind, home: s.home)], t.km, t.min);

  Future<void> _preview() async {
    final n = ++_pv;
    try {
      final po = VOpts()
        ..vehicle = o.vehicle
        ..map = o.map
        ..secs = o.secs
        ..shape = o.shape;
      final v = TripVideo3D(_copy(widget.trip), po);
      final b = await v.poster3d(() => n != _pv || !mounted);
      if (!mounted || n != _pv || b == null) return;
      setState(() => preview = b);
    } catch (_) {}
  }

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
      kind: '3d',
      trip: trip,
      opts: opts,
      ticket: tk,
      make: (onProgress, cancelled) async {
        final v = TripVideo3D(_copy(trip), opts);
        final r = await v.make3d(onProgress: onProgress, cancelled: cancelled);
        return (
          out: r,
          found: v.scenes.isEmpty
              ? ''
              : 'Street views for ${v.streetCount} of ${v.scenes.length} places'
                  '${v.streetCount < v.scenes.length ? ' (the others get a 3D orbit)' : ''}',
        );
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
              ChoiceChip(label: Text(it.$2), selected: it.$1 == v, onSelected: busy ? null : (_) => on(it.$1))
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
          Icon(Icons.view_in_ar, color: TG.mk),
        gap(10),
        const Expanded(child: Text('3D trip video', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
          IconButton(tooltip: busy ? 'Hide (the video keeps being made)' : 'Close',
              onPressed: () => Navigator.pop(context),
              icon: Icon(busy ? Icons.keyboard_arrow_down : Icons.close)),
        ]),
        mu('The 3D map follows your vehicle along the highway; near each place the camera comes down behind the vehicle '
            'and drives through the streets with 3D buildings around it, then dives in to a street-level photo of the place '
            '(or circles it in 3D where there are no street photos), with a mini-map of the route in the corner.'),
        if (!StreetView.on) ...[
          gap(8),
          Text('Street photos are not switched on in this build — every place gets a 3D orbit instead.',
              style: TextStyle(color: TG.coral, fontSize: TS.m)),
        ],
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
        _chips<int>('Length', o.secs, const [(20, '20 s'), (30, '30 s'), (45, '45 s'), (60, '60 s')], (v) => _set(() => o.secs = v)),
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
                child: Text(sink.isWeb ? 'Video downloaded — find it in your Downloads folder.' : 'Your 3D video is ready!',
                    style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
          if (found.isNotEmpty) ...[gap(4), mu(found, size: 12)],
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
              onPressed: _make, icon: const Icon(Icons.view_in_ar), label: Text('Create ${o.secs}-second 3D video')),
          gap(6),
          mu('Needs internet for the map and street pictures. Takes about ${o.fullHd ? '2–5' : '1–3'} minutes.', size: 12),
        ],
      ]),
    );
  }
}
