import 'package:flutter/material.dart';

import '../core/store.dart';
import '../core/util.dart';
import '../services/diary_store.dart';
import '../services/map_extras.dart';
import '../services/map_style.dart';
import '../services/net.dart';
import '../services/offline_tiles.dart';
import '../state/app_state.dart';
import 'ac_field.dart';
import 'friends_sheet.dart';
import '../services/friends.dart';
import 'trip_video_sheet.dart';
import 'trip_video_3d_sheet.dart';
import 'common.dart';
import 'help_sheet.dart';
import 'map_view.dart';
import 'nav_extras_ui.dart';
import 'nav_view.dart';
import 'places_sheet.dart';
import 'regions_sheet.dart';
import '../services/auth.dart';
import 'sheet_content.dart';
import 'suggest_page.dart';

/// Map tab: search bar, map, buttons and the sliding panel.
class MapTab extends StatefulWidget {
  const MapTab({super.key});
  @override
  State<MapTab> createState() => _MapTabState();
}

class _MapTabState extends State<MapTab> {
  final mapKey = GlobalKey<TgMapState>();
  final sheetCtl = DraggableScrollableController();
  /// The list inside the panel. Kept so it can be scrolled back to the top when the panel is moved by the app:
  /// a list left scrolled down makes the panel ignore upward drags (Flutter scrolls the list instead).
  ScrollController? _sc;
  bool barMin = false, opts = false;
  static const sizes = {'peek': .16, 'half': .46, 'full': .88};

  @override
  void initState() {
    super.initState();
    app.sheetReq.addListener(_sheet);
    app.barMinReq.addListener(_bar);
    // a hazard / diary photo marker tapped on the map
    MapExtras.onTap = (k) {
      if (!mounted) return;
      if (k.startsWith('hz:')) {
        openHazardVote(context, k.substring(3));
      } else if (k.startsWith('photo:')) {
        final ph = app.dest?.photos.where((x) => x['id'] == k.substring(6)).firstOrNull;
        if (ph == null) return;
        showDialog(
            context: context,
            builder: (_) => Dialog(
                insetPadding: const EdgeInsets.all(10),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: InteractiveViewer(child: DiaryStore.image(toS(ph['path']), fit: BoxFit.contain))),
                  if (toS(ph['n']).isNotEmpty) Padding(padding: const EdgeInsets.all(10), child: Text(toS(ph['n']))),
                ])));
      }
    };
    // signed in to make a trip video → open the video screen right away
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && app.pendVideo && Auth.signedIn) {
        app.pendVideo = false;
        if (pendVideo3d) {
          pendVideo3d = false;
          openTripVideo3D(context);
        } else {
          openTripVideo(context);
        }
      }
      if (!app.pendVideo) pendVideo3d = false;
    });
  }

  @override
  void dispose() {
    app.sheetReq.removeListener(_sheet);
    app.barMinReq.removeListener(_bar);
    super.dispose();
  }

  void _sheet() {
    final s = sizes[app.sheetReq.value] ?? .46;
    _listTop();
    if (sheetCtl.isAttached) {
      sheetCtl.animateTo(s, duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
    }
  }

  void _listTop() {
    final c = _sc;
    if (c != null && c.hasClients && c.offset > 0) c.jumpTo(0);
  }

  /// Dragging the grey handle at the top of the panel always moves the panel (never the list inside it).
  void _handleDrag(DragUpdateDetails d) {
    if (!sheetCtl.isAttached) return;
    _listTop();
    final h = MediaQuery.sizeOf(context).height;
    sheetCtl.jumpTo((sheetCtl.size - d.delta.dy / h).clamp(.1, .9));
  }

  void _handleEnd(DragEndDetails d) {
    if (!sheetCtl.isAttached) return;
    final v = d.primaryVelocity ?? 0, cur = sheetCtl.size;
    const snaps = [.16, .46, .88];
    double to;
    if (v < -400) {
      to = snaps.firstWhere((x) => x > cur + .02, orElse: () => snaps.last);
    } else if (v > 400) {
      to = snaps.lastWhere((x) => x < cur - .02, orElse: () => snaps.first);
    } else {
      to = snaps.reduce((a, b) => (a - cur).abs() < (b - cur).abs() ? a : b);
    }
    sheetCtl.animateTo(to, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
  }

  void _handleTap() {
    if (!sheetCtl.isAttached) return;
    _listTop();
    sheetCtl.animateTo(sheetCtl.size < .3 ? .46 : (sheetCtl.size < .6 ? .88 : .16),
        duration: const Duration(milliseconds: 240), curve: Curves.easeOut);
  }

  void _bar() {
    if (mounted) {
      setState(() {
        barMin = app.barMinReq.value;
        if (barMin) opts = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final a = app;
        return PopScope(
          // the phone's Back button leaves navigation instead of the app
          canPop: !a.navOn,
          onPopInvokedWithResult: (did, _) {
            if (!did && app.navOn) app.exitNavigation();
          },
          child: Stack(children: [
          Positioned.fill(key: const ValueKey('map'), child: TgMap(key: mapKey, bottomPad: a.navOn ? h * .2 : h * .46)),
          if (a.navOn) KeyedSubtree(key: const ValueKey('nav'), child: NavOverlay()) else ...[
          // right-hand buttons
          // (every layer has a key: layers come and go — Add place, the Route card, the Start banner — and without
          //  keys Flutter matched them by position, throwing the panel away and making a new one each time)
          Positioned(
            key: const ValueKey('btns'),
            right: 10,
            top: MediaQuery.paddingOf(context).top + (barMin ? 70 : 200),
            child: Column(children: [
              // Trip Mode on: places, visiting order, entry point. Off: plain A → B like Google Maps.
              _round(a.tripMode ? Icons.luggage : Icons.luggage_outlined, a.tripMode ? 'Trip Mode: on' : 'Trip Mode: off',
                  () => a.setTripMode(!a.tripMode),
                  on: a.tripMode),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(a.tripMode ? 'Trip on' : 'Trip off',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: TG.tx, shadows: [
                      Shadow(blurRadius: 3, color: TG.light ? Colors.white : Colors.black),
                    ])),
              ),
              gap(8),
              _round(a.trk.on ? (a.trk.follow ? Icons.navigation : Icons.my_location) : Icons.navigation_outlined,
                  a.trk.on ? (!a.trk.follow ? 'Re-center on me' : 'Stop tracking') : (a.dest != null ? 'Start live navigation' : 'Track my location'), a.trkButton,
                  on: a.trk.on),
              gap(8),
              _round(Icons.layers_outlined, 'Map style: light / dark, satellite', () => _styleSheet(context)),
              gap(8),
              // 👥 friends sharing their location (groups of up to 10)
              ListenableBuilder(
                listenable: Friends.i,
                builder: (_, __) => _round(Icons.group_outlined, 'Friends', () => openFriends(context), on: Friends.i.show),
              ),
              gap(8),
              // 📍 my live location: moves the map to you and makes it the start of the next search
              _round(Icons.my_location, 'My live location', () => a.locateMe(startHere: true)),
              // the trip video is made from the road you travelled: enabled for everyone once the trip is
              // finished (1 free video per account, then Subscribe — checked in openTripVideo)
              if (a.dest != null && a.dest!.done) ...[
                gap(8),
                _round(Icons.movie_creation_outlined, 'Make a trip video', () => openTripVideo(context), on: true),
                gap(8),
                // separate 3D video (street views at the places) — same sign-in / free video / subscription rules
                _round(Icons.view_in_ar, '3D view: trip video with street views', () => openTripVideo3D(context), on: true),
              ],
            ]),
          ),
          // add place (Trip Mode only)
          if (a.tripMode)
            Positioned(
              key: const ValueKey('add'),
              left: 10,
              top: MediaQuery.paddingOf(context).top + (barMin ? 70 : 200),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: TG.card, foregroundColor: TG.tx),
                onPressed: () {
                  if (a.pinPt != null && !a.pinPt!.review && (sugDraft.files.isNotEmpty || sugDraft.name.text.isNotEmpty)) {
                    openSuggest(context);
                  } else {
                    startPin();
                  }
                },
                icon: const Icon(Icons.add_location_alt_outlined, size: 18),
                label: const Text('Add place'),
              ),
            ),
          // tracking with a place to go to: offer the full-screen navigation (like Google Maps' Start)
          if (a.trk.on && a.trk.navTo.isNotEmpty)
            Positioned(
              key: const ValueKey('start'),
              left: 10,
              right: 60,
              top: MediaQuery.paddingOf(context).top + (barMin ? 70 : 200) + 48,
              child: Material(
                color: TG.rt,
                borderRadius: BorderRadius.circular(14),
                elevation: 6,
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: a.startNavigation,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('🧭 ${a.trk.navTo}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15)),
                          Text('${dist(a.trk.remKm * 1000)} · ~${fmt(a.trk.remMin)}',
                              style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
                        ]),
                      ),
                      const Text('Start ›', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15)),
                    ]),
                  ),
                ),
              ),
            ),
          // pin bar (suggest a place / admin review)
          if (a.sugMode || (a.pinPt != null && a.pinPt!.review))
            Positioned(
                key: const ValueKey('pin'),
                left: 10,
                right: 10,
                top: MediaQuery.paddingOf(context).top + (barMin ? 70 : 200) + 48,
                child: PinBar()),
          // a name tapped on the map: what it is, how far, and a Route button
          if (a.mapPick != null && !a.sugMode && a.pinPt == null)
            Positioned(
                key: const ValueKey('pick'),
                left: 10,
                right: 60,
                top: MediaQuery.paddingOf(context).top + (barMin ? 70 : 200) + (a.trk.on && a.trk.navTo.isNotEmpty ? 110 : 48),
                child: _PickCard(a.mapPick!)),
          // the panel: stays where it is when the keyboard opens (the keyboard simply covers it)
          Positioned.fill(key: const ValueKey('sheet'), child: DraggableScrollableSheet(
            controller: sheetCtl,
            initialChildSize: .16,
            minChildSize: .1,
            maxChildSize: .9,
            snap: true,
            snapSizes: const [.16, .46, .88],
            builder: (context, sc) {
              _sc = sc;
              return Material(
                color: TG.card,
                elevation: 12,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
                child: SheetContent(sc: sc, onDrag: _handleDrag, onDragEnd: _handleEnd, onTap: _handleTap),
              );
            },
          )),
          // search bar
          Positioned(key: const ValueKey('search'), left: 0, right: 0, top: 0, child: SafeArea(bottom: false, child: _searchBar(context))),
          ],
          // map data credit: at the very bottom of the page
          Positioned(
            key: const ValueKey('credit'),
            left: 0,
            right: 0,
            bottom: 2,
            child: IgnorePointer(
              child: Text(MapStyle.attribution(MapStyle.lyr()),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 9, color: TG.mu)),
            ),
          ),
          if (a.busyN > 0)
            Positioned(
                key: const ValueKey('busy'),
                left: 0,
                right: 0,
                top: MediaQuery.paddingOf(context).top,
                child: const LinearProgressIndicator(minHeight: 2.5)),
        ]));
      },
    );
  }

  /// Map style: Map (light / dark) / Classic / Satellite / Hybrid.
  void _styleSheet(BuildContext context) {
    final a = app;
    showModalBottomSheet(
      context: context,
      backgroundColor: TG.card,
      builder: (_) => StatefulBuilder(
        builder: (context, set) {
          Widget chip(String label, bool sel, VoidCallback f) => ChoiceChip(
              label: Text(label),
              selected: sel,
              onSelected: (_) {
                f();
                a.notify();
                set(() {});
              });
          final l = MapStyle.lyr(), t = MapStyle.theme();
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Map style', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              gap(12),
              mu('Map type'),
              gap(6),
              Wrap(spacing: 8, runSpacing: 6, children: [
                chip('🗺️ Map', l == 'map', () => setLyr('map')),
                chip('🛰️ Satellite', l == 'sat', () => setLyr('sat')),
                chip('Hybrid', l == 'hyb', () => setLyr('hyb')),
              ]),
              gap(14),
              mu('Colours (Map)'),
              gap(6),
              Wrap(spacing: 8, runSpacing: 6, children: [
                chip('☀️ Light', t == 'light', () => MapStyle.setTheme('light')),
                chip('🌙 Dark', t == 'dark', () => MapStyle.setTheme('dark')),
              ]),
              gap(14),
              mu('Hills'),
              gap(6),
              Wrap(spacing: 8, children: [
                chip('⛰️ Show hills (3D terrain)', MapStyle.terrain(), () {
                  final on = !MapStyle.terrain();
                  MapStyle.setTerrain(on);
                  if (on) {
                    a.cam(CamReq(tilt: 55));
                    a.toast('Hills on — tilt the map with two fingers to see them in 3D', ms: 5000);
                  } else {
                    a.cam(CamReq(tilt: 0));
                  }
                }),
              ]),
              gap(10),
              mu(Net.online
                  ? 'Map: clean vector map from OpenStreetMap — bridges and flyovers have a darker outline.'
                  : 'Offline: the map saved with “Save offline” is shown until you are back online.',
                  size: 12),
            ]),
          );
        },
      ),
    );
  }

  Widget _round(IconData ic, String tip, VoidCallback cb, {bool on = false}) => Material(
        color: on ? TG.rt : TG.card,
        shape: const CircleBorder(),
        elevation: 4,
        child: IconButton(tooltip: tip, onPressed: cb, icon: Icon(ic, color: on ? Colors.white : TG.tx)),
      );

  void startPin() {
    final a = app;
    if (a.curTab != 'map') a.go('map');
    a.sugPage = false;
    a.sugMode = true;
    if (a.pinPt != null && a.pinPt!.review) a.pinPt = null;
    a.sheet('peek');
    a.notify();
  }

  Widget _searchBar(BuildContext context) {
    final a = app;
    if (barMin) {
      final s = a.q0Ctrl.text.trim(), d = a.qCtrl.text.trim();
      return Padding(
        padding: const EdgeInsets.all(10),
        child: Material(
          color: TG.card,
          elevation: 6,
          borderRadius: BorderRadius.circular(28),
          child: InkWell(
            borderRadius: BorderRadius.circular(28),
            onTap: () => setState(() => barMin = false),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(children: [
                const Text('🔍'),
                gap(10),
                Expanded(
                    child: Text(d.isNotEmpty ? (s.isNotEmpty ? '$s → $d' : d) : 'Search a destination',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                mu('Edit'),
              ]),
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Material(
        color: TG.card,
        elevation: 6,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(
                  child: AcField(
                      ctrl: a.q0Ctrl,
                      hint: 'Start (e.g. Dharmapuri or My location)',
                      onPick: (_) {
                        if (a.qCtrl.text.trim().isNotEmpty && !a.busy) a.search();
                      },
                      onSubmit: a.search)),
              TextButton.icon(
                  onPressed: () async {
                    if (await uiConfirm(context, 'Reset the map?',
                        'This clears the map and the search boxes. Your saved trips, visited places and history are kept.', 'Reset')) {
                      a.reset();
                    }
                  },
                  icon: const Icon(Icons.restart_alt, size: 18),
                  label: const Text('Reset')),
            ]),
            for (var i = 0; i < a.stp.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(children: [
                  CircleAvatar(
                      radius: 11,
                      backgroundColor: Colors.white,
                      child: Text(String.fromCharCode(66 + i),
                          style: const TextStyle(color: TG.rt, fontWeight: FontWeight.w700, fontSize: 11))),
                  gap(6),
                  Expanded(
                      child: AcField(
                          ctrl: a.stp[i].ctrl,
                          hint: 'Stop ${i + 1} (e.g. Erode)',
                          myLoc: false,
                          onChanged: (v) => a.stopText(i, v),
                          onPick: (_) {
                            if (a.dest != null && !a.busy) a.search();
                          },
                          onSubmit: a.search)),
                  IconButton(tooltip: 'Move up', visualDensity: VisualDensity.compact, onPressed: i == 0 ? null : () => a.moveStop(i, i - 1), icon: const Icon(Icons.arrow_upward, size: 18)),
                  IconButton(tooltip: 'Move down', 
                      visualDensity: VisualDensity.compact,
                      onPressed: i == a.stp.length - 1 ? null : () => a.moveStop(i, i + 1),
                      icon: const Icon(Icons.arrow_downward, size: 18)),
                  IconButton(tooltip: 'Close', visualDensity: VisualDensity.compact, onPressed: () => a.removeStop(i), icon: const Icon(Icons.close, size: 18)),
                ]),
              ),
            gap(6),
            Row(children: [
              Expanded(
                  child: AcField(
                      ctrl: a.qCtrl,
                      hint: 'Destination (e.g. Yercaud)',
                      onPick: (_) {
                        if (!a.busy) a.search();
                      },
                      onSubmit: a.search)),
              gap(6),
              FilledButton(
                  onPressed: a.busy ? null : a.search,
                  child: a.busy ? spin(16) : const Text('Go')),
              IconButton(tooltip: 'More options', onPressed: () => setState(() => opts = !opts), icon: const Icon(Icons.more_horiz)),
              IconButton(
                  tooltip: 'Hide search',
                  onPressed: () => setState(() {
                        barMin = true;
                        opts = false;
                      }),
                  icon: const Icon(Icons.expand_less)),
            ]),
            Row(children: [
              TextButton(
                  onPressed: a.stp.length >= 5 ? null : a.addStop,
                  child: Text(a.stp.length >= 5 ? 'Up to 5 stops' : '＋ Add stop')),
              TextButton(onPressed: a.swap, child: const Text('⇅ Swap')),
            ]),
            if (opts) _options(context),
          ]),
        ),
      ),
    );
  }

  Widget _options(BuildContext context) {
    final a = app;
    final hasKey = Net.ttAvail();
    return Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
      DropdownButton<String>(
        value: MapStyle.lyr(),
        items: const [
          DropdownMenuItem(value: 'map', child: Text('Map (default)')),
          DropdownMenuItem(value: 'sat', child: Text('Satellite (with names)')),
          DropdownMenuItem(value: 'hyb', child: Text('Hybrid (roads + names)')),
        ],
        onChanged: (v) {
          setLyr(v ?? 'sat');
          a.notify();
        },
      ),
      DropdownButton<String>(
        value: hasKey ? Net.prov() : 'osm',
        items: [
          const DropdownMenuItem(value: 'osm', child: Text('Maps: OpenStreetMap')),
          DropdownMenuItem(value: 'tomtom', enabled: hasKey, child: Text(hasKey ? 'Maps: TomTom' : 'Maps: TomTom (no key set)')),
        ],
        onChanged: (v) {
          Store.lsSet('prov', v);
          Net.ttDown = 0;
          a.notify();
          a.toast(v == 'tomtom'
              ? 'Showing the TomTom map'
              : 'Showing the OpenStreetMap map${hasKey ? ' — routes and live traffic still use TomTom' : ''}');
        },
      ),
      DropdownButton<int>(
        value: a.radius,
        items: const [
          DropdownMenuItem(value: 5000, child: Text('5 km')),
          DropdownMenuItem(value: 10000, child: Text('10 km')),
          DropdownMenuItem(value: 20000, child: Text('20 km')),
          DropdownMenuItem(value: 40000, child: Text('40 km')),
        ],
        onChanged: (v) {
          a.radius = v ?? 10000;
          a.notify();
        },
      ),
      // (the "Saved offline…" list was removed — saved trips open from the Trip tab, and offline searches use the saved copy)
      OutlinedButton(
          onPressed: () => a.saveOffline((pts, paths, prog) => OfflineTiles.save(a.dest!.name, pts, paths, TG.light, prog)),
          child: const Text('⬇ Save offline')),
      FilterChip(
          label: const Text('Set start on map'),
          selected: a.picking,
          onSelected: (v) {
            a.picking = v;
            a.notify();
          }),
      FilterChip(
          label: const Text('🚦 Traffic'),
          selected: MapStyle.traffic(),
          onSelected: (v) {
            if (!Net.ttOn()) {
              a.toast('The traffic layer needs a TomTom key and internet');
              return;
            }
            Store.lsSet('traffic', MapStyle.traffic() ? null : 1);
            a.notify();
            a.toast(MapStyle.traffic() ? 'Traffic layer on: green = moving, orange/red = slow' : 'Traffic layer off');
          }),
      OutlinedButton(onPressed: () => openPlacesSheet(context), child: const Text('📌 Offline places')),
      OutlinedButton(onPressed: () => openRegions(context), child: const Text('🗺️ Download regions')),
      OutlinedButton(onPressed: () => openNavSettings(context), child: const Text('🔊 Voice & navigation')),
      OutlinedButton(onPressed: () => openHelp(context), child: const Text('💬 Help')),
      DropdownButton<String>(
        value: TG.light ? 'light' : 'dark',
        items: const [
          DropdownMenuItem(value: 'dark', child: Text('Theme: Night')),
          DropdownMenuItem(value: 'light', child: Text('Theme: Day')),
        ],
        onChanged: (v) => setTheme(v ?? 'dark'),
      ),
    ]);
  }
}

/// A place name tapped on the map.
class _PickCard extends StatelessWidget {
  final ({String n, String kind, LL ll}) p;
  const _PickCard(this.p);

  @override
  Widget build(BuildContext context) {
    final a = app;
    final g = a.trk.pos != null ? LL(a.trk.pos!.a, a.trk.pos!.o) : (a.gpsPos != null ? LL(a.gpsPos!.lat, a.gpsPos!.lng) : null);
    final km = g == null ? null : havLL(g, p.ll);
    final kind = p.kind.isEmpty ? '' : '${p.kind[0].toUpperCase()}${p.kind.substring(1)}';
    final far = km == null ? '' : (km < 1 ? '${(km * 1000).round()} m away' : '${km.toStringAsFixed(km < 10 ? 1 : 0)} km away');
    return Material(
      color: TG.card,
      elevation: 8,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(p.n, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              if (kind.isNotEmpty || far.isNotEmpty) mu([kind, far].where((x) => x.isNotEmpty).join(' · '), size: 12.5),
            ]),
          ),
          gap(6),
          FilledButton.icon(
              onPressed: a.busy ? null : a.routeToPick,
              icon: const Icon(Icons.directions, size: 18),
              label: const Text('Route')),
          IconButton(tooltip: 'Close', onPressed: a.clearPick, icon: const Icon(Icons.close, size: 20)),
        ]),
      ),
    );
  }
}

/// "📌 Suggest a place" bar while dropping a pin, or "Reviewing: …" for the admin.
class PinBar extends StatefulWidget {
  const PinBar({super.key});
  @override
  State<PinBar> createState() => _PinBarState();
}

class _PinBarState extends State<PinBar> {
  String info = '';
  bool busy = false;
  @override
  Widget build(BuildContext context) {
    final a = app;
    final p = a.pinPt;
    return Material(
      color: TG.card,
      elevation: 8,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: p != null && p.review
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.rich(TextSpan(children: [
                  const TextSpan(text: 'Reviewing: ', style: TextStyle(fontWeight: FontWeight.w700)),
                  TextSpan(text: p.n)
                ])),
                gap(6),
                Wrap(spacing: 8, children: [
                  FilledButton(
                      onPressed: () {
                        a.pinPt = null;
                        a.go('admin');
                      },
                      child: const Text('← Back to Admin')),
                  OutlinedButton(
                      onPressed: () {
                        a.pinPt = null;
                        a.notify();
                      },
                      child: const Text('Close')),
                ]),
              ])
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('📌 Suggest a place', style: TextStyle(fontWeight: FontWeight.w700)),
                mu(busy
                    ? 'Getting your location…'
                    : info.isNotEmpty
                        ? info
                        : p != null
                            ? 'Pin at ${p.a.toStringAsFixed(5)}, ${p.o.toStringAsFixed(5)} — tap the map again to move it.'
                            : 'Tap the map exactly where the place is, or use your live location.'),
                gap(6),
                Wrap(spacing: 8, children: [
                  OutlinedButton(
                      onPressed: () async {
                        final t = a.trk.pos;
                        if (t != null) {
                          _setPin(t.a, t.o, t.acc);
                          return;
                        }
                        setState(() => busy = true);
                        final g = await a.getGps();
                        setState(() => busy = false);
                        if (g == null) {
                          setState(() => info = 'Could not get your location. Allow location access, or tap the map.');
                          return;
                        }
                        _setPin(g.lat, g.lng, 0);
                      },
                      child: const Text('📍 My location')),
                  FilledButton(onPressed: p == null ? null : () => openSuggest(context), child: const Text('Next →')),
                  OutlinedButton(
                      onPressed: () {
                        a.sugMode = false;
                        a.pinPt = null;
                        a.notify();
                      },
                      child: const Text('Cancel')),
                ]),
              ]),
      ),
    );
  }

  void _setPin(double la, double lo, double acc) {
    final a = app;
    a.pinPt = Pin(la, lo, acc: acc);
    if (a.trk.on) a.trk.follow = false;
    a.cam(CamReq(center: LL(la, lo), zoom: 16));
    a.notify();
  }
}

