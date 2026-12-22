import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../core/models.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/bg_location.dart';
import '../services/hazards.dart';
import '../services/live_share.dart';
import '../services/map_extras.dart';
import '../services/place_files.dart';
import '../services/voice.dart';
import 'bike_icons.dart';
import 'common.dart';

// ---------------------------------------------------------------- report a hazard (one tap while navigating)
void openReportHazard(BuildContext context) {
  final a = app;
  final pos = a.trk.pos;
  if (pos == null) {
    a.toast('Waiting for your location…');
    return;
  }
  showAppSheet(useSafeArea: true,
    context: context,
    backgroundColor: TG.card,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Report on the road', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w800)),
          mu('Drivers coming this way will be warned about 300 m before it.', size: 12.5),
          gap(12),
          GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.15,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (final k in Hazards.kinds.entries)
                Material(
                  color: TG.soft,
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () async {
                      Navigator.pop(c);
                      final p = a.trk.pos ?? pos;
                      final err = await Hazards.i.report(k.key, LL(p.a, p.o), p.h);
                      a.toast(err ?? '${k.value.$1} Thanks! ${k.value.$2} reported.');
                    },
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Text(k.value.$1, style: const TextStyle(fontSize: 30)),
                      gap(4),
                      Text(k.value.$2, textAlign: TextAlign.center, style: const TextStyle(fontSize: TS.m, fontWeight: FontWeight.w600)),
                    ]),
                  ),
                ),
            ],
          ),
        ]),
      ),
    ),
  );
}

/// A hazard marker tapped on the map: still there?
void openHazardVote(BuildContext context, String id) {
  final h = Hazards.i.list.where((x) => x.id == id).firstOrNull;
  if (h == null) return;
  final k = Hazards.kinds[h.type] ?? Hazards.kinds['other']!;
  showAppSheet(useSafeArea: true,
    context: context,
    backgroundColor: TG.card,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${k.$1} ${k.$2}', style: const TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w800)),
          mu('Reported ${ftShort(h.t)} · confirmed by ${h.ups} driver${h.ups == 1 ? '' : 's'}', size: 12.5),
          gap(12),
          Row(children: [
            Expanded(
                child: FilledButton(
                    onPressed: () {
                      Navigator.pop(c);
                      Hazards.i.vote(id, true);
                      app.toast('Thanks for confirming');
                    },
                    child: const Text('Still there'))),
            gap(8),
            Expanded(
                child: OutlinedButton(
                    onPressed: () {
                      Navigator.pop(c);
                      Hazards.i.vote(id, false);
                      app.toast('Thanks — marked as gone');
                    },
                    child: const Text('Not there'))),
          ]),
        ]),
      ),
    ),
  );
}

// ---------------------------------------------------------------- petrol pumps / CNG / EV chargers along the route
final _fuelCat = RegExp(r'gas_station|fuel|petrol|cng|lpg', caseSensitive: false);
final _fuelName = RegExp(r'petrol|fuel|filling station|indian oil|iocl|bharat petroleum|bpcl|hpcl|hindustan petroleum|nayara|reliance petrol|\bcng\b|jio-bp|shell',
    caseSensitive: false);
final _evCat = RegExp(r'charging|ev_', caseSensitive: false);
final _evName = RegExp(r'charging station|ev charg|ev station|tata power ez|statiq|chargezone|ather grid|zeon|electric vehicle', caseSensitive: false);

/// ⛽ Fuel stops ahead on the road you are following (or the trip's route): within 2 km of the line.
void openFuelStops(BuildContext context) {
  showAppSheet(useSafeArea: true,
    context: context,
    isScrollControlled: true,
    backgroundColor: TG.card,
    builder: (_) => const FractionallySizedBox(heightFactor: .75, child: _FuelSheet()),
  ).whenComplete(() {
    if (!app.navOn) MapExtras.i.clear('fuel');
  });
}

class _FuelSheet extends StatefulWidget {
  const _FuelSheet();
  @override
  State<_FuelSheet> createState() => _FuelSheetState();
}

class _FuelSheetState extends State<_FuelSheet> {
  bool ev = false, busy = true;
  String msg = '';
  List<(PFPlace, double, double)> l = [];
  double from = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final a = app;
    setState(() {
      busy = true;
      msg = '';
    });
    // the road ahead: the leg being navigated (from where you are), else the trip's route
    final leg = a.trk.on ? a.trk.navLeg : null;
    var pts = <LL>[];
    from = 0;
    if (leg != null && leg.cum != null && leg.cum!.length == leg.pts.length) {
      var i = 0;
      while (i < leg.pts.length - 1 && leg.cum![i] < a.trk.navS) {
        i++;
      }
      pts = leg.pts.sublist(i);
    } else if (a.route != null && a.route!.pts.length > 1) {
      pts = a.route!.pts;
    } else if (a.tour != null) {
      pts = [for (final t in a.tour!.legs) ...t.pts];
    }
    if (pts.length < 2) {
      setState(() {
        busy = false;
        msg = 'Open a trip with a road route first.';
      });
      return;
    }
    if (!PlaceFiles.on) {
      setState(() {
        busy = false;
        msg = 'Offline place search is not set up in this build (PLACES_URL), so stops along the road can\'t be listed.';
      });
      return;
    }
    final r = await PlaceFiles.alongRoute(pts, 2, ev ? _evCat : _fuelCat, name: ev ? _evName : _fuelName);
    if (!mounted) return;
    MapExtras.i.set('fuel', [
      for (final x in r) XPt(LL(x.$1.a, x.$1.o), ev ? 'E' : 'F', ev ? '#00897b' : '#2e7d32', label: x.$1.n),
    ]);
    setState(() {
      l = r;
      busy = false;
      msg = r.isEmpty ? 'No ${ev ? 'EV chargers' : 'petrol pumps'} found within 2 km of the road.' : '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final a = app;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: ListView(children: [
        Row(children: [
          Icon(Icons.local_gas_station_outlined, color: TG.mk),
        gap(10),
        const Expanded(child: Text('Fuel & charging on the way', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
          IconButton(tooltip: 'Close', onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close)),
        ]),
        Wrap(spacing: 8, children: [
          ChoiceChip(
              avatar: const Icon(Icons.local_gas_station_outlined, size: 18),
              label: const Text('Petrol · Diesel · CNG'),
              selected: !ev,
              onSelected: (_) {
                ev = false;
                _load();
              }),
          ChoiceChip(
              avatar: const Icon(Icons.ev_station_outlined, size: 18),
              label: const Text('EV chargers'),
              selected: ev,
              onSelected: (_) {
                ev = true;
                _load();
              }),
        ]),
        gap(8),
        mu('Within 2 km of ${a.trk.on && a.trk.navLeg != null ? 'the road ahead of you' : 'the trip\'s road'}, in the order you pass them.',
            size: 12),
        gap(8),
        if (busy) Row(children: [spin(18), gap(10), mu('Looking along the road…')]),
        if (msg.isNotEmpty) mu(msg),
        for (final x in l)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: CircleAvatar(backgroundColor: ev ? const Color(0xFF00897B) : const Color(0xFF2E7D32), child: Icon(ev ? Icons.ev_station_outlined : Icons.local_gas_station_outlined, color: Colors.white)),
            title: Text(x.$1.n, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: mu('${x.$2 < 1 ? 'Now' : 'In ${x.$2.toStringAsFixed(x.$2 < 10 ? 1 : 0)} km'} · '
                '${x.$3 < .1 ? 'on the road' : '${(x.$3 * 1000).round()} m off the road'}${x.$1.ar.isNotEmpty ? ' · ${x.$1.ar}' : ''}',
                size: 12),
            trailing: TextButton(
                onPressed: () {
                  Navigator.of(context).maybePop();
                  final p = Place(n: x.$1.n, a: x.$1.a, o: x.$1.o, t: ev ? 'EV charger' : 'Petrol pump');
                  if (a.navOn) {
                    a.detourTo(p);
                  } else {
                    a.focusOn(p.a, p.o);
                  }
                },
                child: Text(a.navOn ? 'Go' : 'Show')),
          ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- voice & navigation settings
void openNavSettings(BuildContext context) {
  showAppSheet(useSafeArea: true,
    context: context,
    backgroundColor: TG.card,
    isScrollControlled: true,
    builder: (_) => ListenableBuilder(
      listenable: Voice.i,
      builder: (context, _) {
        final v = Voice.i;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Voice & navigation', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w800)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: v.on,
                title: const Text('Spoken directions'),
                subtitle: mu('Turns about 1 km, 300 m and right before them; speed and hazard warnings', size: 12),
                onChanged: (x) => v.on = x,
              ),
              mu('Language'),
              gap(4),
              Wrap(spacing: 8, children: [
                for (final l in Voice.langs.entries)
                  ChoiceChip(
                      label: Text(l.value),
                      selected: v.lang == l.key,
                      onSelected: (_) {
                        v.lang = l.key;
                        v.preview();
                      }),
              ]),
              gap(12),
              mu('Car icon (when you navigate by car)'),
              gap(6),
              const VehicleIconPicker('car'),
              gap(10),
              mu('Bike icon (when you navigate by two-wheeler)'),
              gap(6),
              const VehicleIconPicker('bike'),
              StatefulBuilder(
                builder: (context, set) => SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: BgLocation.enabled,
                  title: const Text('Keep navigating in the background'),
                  subtitle: mu('GPS, re-routing and voice keep going with the screen off or another app open', size: 12),
                  onChanged: (x) {
                    BgLocation.enabled = x;
                    set(() {});
                    app.toast(x ? 'Takes effect the next time you start navigation' : 'Navigation will pause when the app is in the background');
                  },
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: v.autoGuide,
                title: const Text('Audio guide at places'),
                subtitle: mu('Reads a short description aloud when you reach a place', size: 12),
                onChanged: (x) => v.autoGuide = x,
              ),
            ]),
          ),
        );
      },
    ),
  );
}

// ---------------------------------------------------------------- SOS / share live trip
void openLiveShare(BuildContext context) {
  if (!Auth.signedIn) {
    app.loginShown = true;
    app.notify();
    app.toast('Sign in with Google to share your live trip.', ms: 5000);
    return;
  }
  showAppSheet(useSafeArea: true, context: context, backgroundColor: TG.card, isScrollControlled: true, builder: (_) => const _LiveSheet());
}

class _LiveSheet extends StatefulWidget {
  const _LiveSheet();
  @override
  State<_LiveSheet> createState() => _LiveSheetState();
}

class _LiveSheetState extends State<_LiveSheet> {
  bool busy = false;
  int hours = 0;

  int _defHours() {
    final d = app.dest;
    final to = parseYmd(d?.dTo);
    if (to == null) return 12;
    final end = DateTime(to.year, to.month, to.day, 23, 59);
    return end.difference(DateTime.now()).inHours.clamp(2, 24 * 14);
  }

  Future<void> _start() async {
    setState(() => busy = true);
    try {
      final d = app.dest;
      final t = app.navTarget();
      await LiveShare.i.start(
          destName: t?.n ?? d?.name ?? '', dlat: t?.a ?? d?.lat, dlng: t?.o ?? d?.lng, hours: hours > 0 ? hours : _defHours());
    } catch (e) {
      app.toast(errMsg(e, 'Could not start sharing. Try again.'));
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: LiveShare.i,
        builder: (context, _) {
          final s = LiveShare.i;
          final msg = s.message(Auth.sess?.name ?? '');
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('🆘 Share live trip', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w800)),
                mu('A link anyone can open — no app or sign-in — showing where you are and your arrival time, '
                    'updated every 30 s. It stops at the end of the trip, or when you stop it.',
                    size: 12.5),
                gap(12),
                if (!s.on) ...[
                  DropdownButton<int>(
                    value: hours,
                    items: [
                      DropdownMenuItem(value: 0, child: Text('Until the trip ends (${_defHours()} h)')),
                      const DropdownMenuItem(value: 2, child: Text('For 2 hours')),
                      const DropdownMenuItem(value: 8, child: Text('For 8 hours')),
                      const DropdownMenuItem(value: 24, child: Text('For 24 hours')),
                    ],
                    onChanged: (v) => setState(() => hours = v ?? 0),
                  ),
                  gap(8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                        onPressed: busy ? null : _start,
                        icon: busy ? spin(16) : const Icon(Icons.share_location),
                        label: const Text('Start sharing')),
                  ),
                ] else ...[
                  Row(children: [
                    const Icon(Icons.circle, color: Color(0xFFD93025), size: 12),
                    gap(6),
                    Expanded(
                        child: Text('Sharing live until ${ft(s.until)}',
                            style: const TextStyle(fontWeight: FontWeight.w700))),
                  ]),
                  if (s.lastSent > 0) mu('Last update ${ftShort(s.lastSent)}', size: 12),
                  gap(10),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: const Color(0xFF25D366), foregroundColor: Colors.white),
                        onPressed: () => openUrl('https://wa.me/?text=${Uri.encodeComponent(msg)}'),
                        icon: const Icon(Icons.chat),
                        label: const Text('WhatsApp')),
                    OutlinedButton.icon(
                        onPressed: () => SharePlus.instance.share(ShareParams(text: msg)),
                        icon: const Icon(Icons.share),
                        label: const Text('Share…')),
                    OutlinedButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: s.url));
                          app.toast('Link copied');
                        },
                        icon: const Icon(Icons.copy),
                        label: const Text('Copy link')),
                    TextButton(
                        onPressed: () async {
                          await s.stop();
                          app.toast('Stopped sharing — the link no longer shows your location');
                        },
                        child: Text('Stop sharing', style: TextStyle(color: TG.coral))),
                  ]),
                ],
              ]),
            ),
          );
        },
      );
}
