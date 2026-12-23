import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/log.dart';
import '../core/store.dart';
import '../core/util.dart';
import '../services/crossings.dart';
import '../services/diary_store.dart';
import '../services/friends.dart';
import '../services/map_extras.dart';
import '../services/map_places.dart';
import '../services/places.dart';
import '../services/map_style.dart';
import '../services/net.dart';
import '../state/app_state.dart';
import 'ac_field.dart';
import 'app_select.dart';
import 'common.dart';
import 'friends_sheet.dart';
import 'map_view.dart';
import 'nav_extras_ui.dart';
import 'nav_view.dart';
import 'settings_sheet.dart';
import 'sheet_content.dart';
import 'suggest_page.dart';
import 'trip_video_3d_sheet.dart';
import 'trip_video_sheet.dart';
import '../services/auth.dart';

/// Map tab: search bar, map, a few buttons and the sliding panel (a side panel on wide screens).
class MapTab extends StatefulWidget {
  const MapTab({super.key});
  @override
  State<MapTab> createState() => _MapTabState();
}

class _MapTabState extends State<MapTab> {
  final mapKey = GlobalKey<TgMapState>();
  final sheetCtl = DraggableScrollableController();

  /// The list inside the side panel (wide screens).
  final sideSc = ScrollController();

  /// The list inside the panel. Kept so it can be scrolled back to the top when the panel is moved by the app:
  /// a list left scrolled down makes the panel ignore upward drags (Flutter scrolls the list instead).
  ScrollController? _sc;

  /// The search starts as a small "Where to?" bar; tapping it opens the full start / stops / destination editor.
  bool barMin = true;

  /// Height of the page the panel lives in (screen minus the bottom tabs; set on every build).
  double _h = 700;

  /// Panel size the app last asked for (the map keeps fitted routes above it).
  double _req = .46;

  static const panelW = 400.0;

  /// Fixed panel sizes (as before the redesign): closed = handle + trip summary, half, full.
  static const peek = .2;
  static const snaps = [peek, .46, .88];

  @override
  void initState() {
    super.initState();
    app.sheetReq.addListener(_sheet);
    app.barMinReq.addListener(_bar);
    Crossings.i.addListener(app.crossingsChanged);
    Crossings.onNew = (_) => app.toast('🛣️ New road crossing learned here: it is on your map and in your routes now', ms: 6000);
    // a hazard / diary photo marker tapped on the map
    MapExtras.onTap = (k) {
      if (!mounted) return;
      if (k.startsWith('cp:')) {
        // a tourist spot added in the app: its card with a Route button
        final id = k.substring(3);
        final p = Places.comm.where((x) => toS(x['id']) == id).firstOrNull;
        if (p != null) {
          app.pickOnMap(toS(p['name']), toS(p['category']).isNotEmpty ? toS(p['category']) : 'Tourist place',
              LL(toD(p['lat']), toD(p['lng'])));
        }
      } else if (k.startsWith('mp:')) {
        // a shop / building added in the app: its card with a Route button, like a name on the map
        final p = MapPlaces.i.byId[k.substring(3)];
        if (p != null) app.pickOnMap(p.n, p.sub.isNotEmpty ? p.sub : 'Place', p.ll);
      } else if (k.startsWith('hz:')) {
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
    Crossings.i.removeListener(app.crossingsChanged);
    sideSc.dispose();
    super.dispose();
  }

  void _sheet() {
    final r = app.sheetReq.value;
    final s = r == 'peek' ? peek : (r == 'full' ? .88 : .46);
    _req = s;
    Log.add('panel: $r');
    _listTop();
    if (sheetCtl.isAttached) {
      sheetCtl.animateTo(s, duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
    }
  }

  void _listTop() {
    final c = _sc;
    if (c != null && c.hasClients && c.offset > 0) c.jumpTo(0);
  }

  /// Dragging the panel's header always moves the panel (never the list inside it).
  void _handleDrag(DragUpdateDetails d) {
    if (!sheetCtl.isAttached) return;
    _listTop();
    sheetCtl.jumpTo((sheetCtl.size - d.delta.dy / _h).clamp(.1, .9));
  }

  void _handleEnd(DragEndDetails d) {
    if (!sheetCtl.isAttached) return;
    final v = d.primaryVelocity ?? 0, cur = sheetCtl.size;
    final sn = snaps;
    double to;
    if (v < -400) {
      to = sn.firstWhere((x) => x > cur + .02, orElse: () => sn.last);
    } else if (v > 400) {
      to = sn.lastWhere((x) => x < cur - .02, orElse: () => sn.first);
    } else {
      to = sn.reduce((a, b) => (a - cur).abs() < (b - cur).abs() ? a : b);
    }
    _req = to;
    sheetCtl.animateTo(to, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
  }

  void _handleTap() {
    if (!sheetCtl.isAttached) return;
    _listTop();
    final to = sheetCtl.size < .3 ? .46 : (sheetCtl.size < .6 ? .88 : peek);
    _req = to;
    sheetCtl.animateTo(to, duration: const Duration(milliseconds: 240), curve: Curves.easeOut);
  }

  void _bar() {
    if (mounted) setState(() => barMin = app.barMinReq.value);
  }

  /// Open / close the search editor. Kept in step with the app's request, so the next search closes it again.
  void _setBar(bool min) {
    app.barMinReq.value = min;
    setState(() => barMin = min);
  }

  /// How much of the map the panel covers, for fitting routes and trips around it.
  EdgeInsets _mapPad(bool wide) {
    if (app.navOn) return EdgeInsets.only(bottom: _h * .2);
    if (wide) return const EdgeInsets.only(left: panelW);
    final now = sheetCtl.isAttached ? sheetCtl.size : _req;
    return EdgeInsets.only(bottom: _h * math.max(now, _req));
  }

  /// The panel is pulled up high: the floating cards and buttons step aside.
  bool get _sheetHigh => sheetCtl.isAttached && sheetCtl.size > .6;

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    final mq = MediaQuery.of(context);
    _h = mq.size.height - (wide ? 0 : 64 + mq.padding.bottom);
    return ListenableBuilder(
        // the map page stays under the other tabs: it redraws only while open
        listenable: whenTab('map'),
        builder: (context, _) {
          final a = app;
          return PopScope(
              // the phone's Back button leaves navigation instead of the app
              canPop: !a.navOn,
              onPopInvokedWithResult: (did, _) {
                if (!did && app.navOn) app.exitNavigation();
              },
              child: Stack(children: [
                Positioned.fill(
                    key: const ValueKey('map'),
                    child: TgMap(key: mapKey, bottomPad: a.navOn ? _h * .2 : _h * .46, padFn: () => _mapPad(wide))),
                if (a.navOn)
                  KeyedSubtree(key: const ValueKey('nav'), child: NavOverlay())
                else ...[
                  // (every layer has a key: layers come and go — the Route card, the Start banner — and without
                  //  keys Flutter matched them by position, throwing the panel away and making a new one each time)
                  if (wide)
                    Positioned(
                      key: const ValueKey('side'),
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: panelW,
                      child: Material(
                        color: TG.card,
                        elevation: 8,
                        child: SafeArea(
                          right: false,
                          child: Column(children: [
                            _searchBar(context),
                            Expanded(child: SheetContent(sc: sideSc, side: true)),
                          ]),
                        ),
                      ),
                    )
                  else
                    // the panel: stays where it is when the keyboard opens (the keyboard simply covers it)
                    Positioned.fill(
                        key: const ValueKey('sheet'),
                        child: DraggableScrollableSheet(
                          controller: sheetCtl,
                          initialChildSize: peek,
                          minChildSize: .1,
                          maxChildSize: .9,
                          snap: true,
                          snapSizes: snaps,
                          builder: (context, sc) {
                            _sc = sc;
                            return Material(
                              color: TG.card,
                              elevation: 12,
                              borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
                              clipBehavior: Clip.antiAlias,
                              child: SheetContent(sc: sc, onDrag: _handleDrag, onDragEnd: _handleEnd, onTap: _handleTap),
                            );
                          },
                        )),
                  // search bar, the floating cards under it and the two map buttons on the right
                  Positioned(
                    key: const ValueKey('top'),
                    left: wide ? panelW : 0,
                    right: 0,
                    top: 0,
                    child: SafeArea(
                      bottom: false,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        if (!wide) _searchBar(context),
                        ListenableBuilder(
                          listenable: sheetCtl,
                          builder: (context, _) {
                            final hide = !wide && _sheetHigh;
                            return IgnorePointer(
                              ignoring: hide,
                              child: AnimatedOpacity(
                                opacity: hide ? 0 : 1,
                                duration: const Duration(milliseconds: 180),
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(10, wide ? 10 : 0, 10, 0),
                                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Expanded(child: Column(mainAxisSize: MainAxisSize.min, children: _cards(context))),
                                    gap(10),
                                    _rightButtons(context),
                                  ]),
                                ),
                              ),
                            );
                          },
                        ),
                      ]),
                    ),
                  ),
                  // my location (right) and the map credit (left), riding just above the panel
                  Positioned.fill(
                    key: const ValueKey('bottom'),
                    child: ListenableBuilder(
                      listenable: sheetCtl,
                      builder: (context, _) {
                        final above = wide ? 0.0 : _h * (sheetCtl.isAttached ? sheetCtl.size : peek);
                        final hide = !wide && _sheetHigh;
                        return Stack(children: [
                          if (!hide)
                            Positioned(right: 10, bottom: above + 12, child: _locBtn()),
                          if (!hide)
                            Positioned(
                              left: wide ? panelW + 8 : 10,
                              right: 74,
                              bottom: above + (wide ? 6 : 8),
                              child: IgnorePointer(
                                child: Text(MapStyle.attribution(MapStyle.lyr()),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: TS.xs, color: TG.tx, shadows: [
                                      Shadow(blurRadius: 4, color: TG.light ? Colors.white : Colors.black),
                                    ])),
                              ),
                            ),
                        ]);
                      },
                    ),
                  ),
                ],
                // other work on the trip (road through the places, road distances…): a card in the middle of the
                // map, not a thin bar at the top. Not while driving, and not under the big loading card.
                Positioned.fill(
                    key: const ValueKey('busy'),
                    child: IgnorePointer(
                        child: BusyCard(
                            on: a.busyN > 0 && !a.jobs.containsKey('video') && a.rerouteMsg.isEmpty && !a.ldOn && !a.navOn,
                            what: a.busyWhat))),
                // another road chosen: "Rerouting…" in the middle of the map until its places are planned
                Positioned.fill(
                    key: const ValueKey('reroute'),
                    child: IgnorePointer(
                      ignoring: a.rerouteMsg.isEmpty,
                      child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 220),
                          child: a.rerouteMsg.isEmpty ? const SizedBox.shrink() : RerouteCard(a.rerouteMsg)),
                    )),
              ]));
        },
      );
  }

  /// Cards under the search bar, stacked so they never overlap: Start navigation, Suggest-a-place pin, tapped name.
  List<Widget> _cards(BuildContext context) {
    final a = app;
    final out = <Widget>[];
    void add(Widget w) {
      if (out.isNotEmpty) out.add(gap(8));
      out.add(w);
    }

    // tracking with a place to go to: offer the full-screen navigation (like Google Maps' Start)
    // (not for a completed trip: it is only looked at until it is reopened)
    if (a.trk.on && a.trk.navTo.isNotEmpty && !(a.dest?.done ?? false)) {
      add(Material(
        key: const ValueKey('start'),
        color: TG.rt,
        borderRadius: BorderRadius.circular(14),
        elevation: 6,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: a.startNavigation,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
            child: Row(children: [
              const Icon(Icons.navigation, color: Colors.white),
              gap(10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(a.trk.navTo,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: TS.l)),
                  Text('${dist(a.trk.remKm * 1000)} · ~${fmt(a.trk.remMin)}',
                      style: const TextStyle(color: Colors.white70, fontSize: TS.m)),
                ]),
              ),
              const Text('Start', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: TS.l)),
              const Icon(Icons.chevron_right, color: Colors.white),
            ]),
          ),
        ),
      ));
    }
    // pin bar (suggest a place / admin review)
    if (a.sugMode || (a.pinPt != null && a.pinPt!.review)) add(PinBar(key: ValueKey('pin')));
    // a name tapped on the map: what it is, how far, and a Route button
    if (a.mapPick != null && !a.sugMode && a.pinPt == null) add(_PickCard(a.mapPick!, key: const ValueKey('pick')));
    return out;
  }

  /// Layers and Friends — the only buttons kept on the map itself.
  Widget _rightButtons(BuildContext context) => Column(children: [
        _round(Icons.layers_outlined, 'Layers: map type, colours, hills, traffic', () => _styleSheet(context)),
        gap(10),
        // friends sharing their location (groups of up to 10)
        ListenableBuilder(
          listenable: Friends.i,
          builder: (_, __) => _round(Icons.group_outlined, 'Friends', () => openFriends(context), on: Friends.i.show),
        ),
      ]);

  /// One location button: tap = show where I am; tap again = follow me; while following, tap = stop.
  Widget _locBtn() {
    final a = app, t = a.trk;
    final recent = a.gpsPos != null && nowMs() - a.gpsT < 60000;
    final IconData ic;
    final String tip;
    VoidCallback cb;
    if (t.on && t.follow) {
      ic = Icons.navigation;
      tip = 'Following you — tap to stop';
      cb = a.stopTrk;
    } else if (t.on) {
      ic = Icons.my_location;
      tip = 'Re-centre on me';
      cb = a.recentre;
    } else if (recent) {
      ic = Icons.my_location;
      tip = 'Follow my location';
      cb = () => a.startTrk();
    } else {
      ic = Icons.location_searching;
      tip = 'Show my location';
      cb = () => a.locateMe(startHere: true);
    }
    return Material(
      color: t.on && t.follow ? TG.rt : TG.card,
      shape: const CircleBorder(),
      elevation: 6,
      child: IconButton(
        tooltip: tip,
        iconSize: 26,
        padding: const EdgeInsets.all(12),
        onPressed: () {
          cb();
          a.notify();
        },
        icon: Icon(ic, color: t.on && t.follow ? Colors.white : TG.rt),
      ),
    );
  }

  /// Layers: map type (picture tiles), map colours, hills, traffic and the map source.
  void _styleSheet(BuildContext context) {
    final a = app;
    showAppSheet(
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (context, set) {
          void done() {
            a.notify();
            set(() {});
          }

          final l = MapStyle.lyr(), t = MapStyle.theme();
          final hasKey = Net.ttAvail();
          Widget tile(String v, String label, IconData ic, List<Color> cols) {
            final sel = l == v;
            return Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () {
                  setLyr(v);
                  done();
                },
                child: Column(children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    height: 72,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: cols),
                      border: Border.all(color: sel ? TG.mk : TG.bd, width: sel ? 3 : 1),
                    ),
                    child: Center(child: Icon(ic, color: Colors.white, size: 28, shadows: const [Shadow(blurRadius: 4)])),
                  ),
                  gap(6),
                  Text(label,
                      style: TextStyle(
                          fontSize: TS.m, fontWeight: sel ? FontWeight.w700 : FontWeight.w500, color: sel ? TG.mk : TG.tx)),
                ]),
              ),
            );
          }

          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(children: [
                  Icon(Icons.layers_outlined, color: TG.mk),
                  gap(10),
                  const Expanded(child: Text('Layers', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
                  IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                ]),
              ),
              mu('Map type'),
              gap(8),
              Row(children: [
                tile('map', 'Map', Icons.map_outlined, const [Color(0xFF9CC9A0), Color(0xFFE8DFC8)]),
                gap(10),
                tile('sat', 'Satellite', Icons.satellite_alt, const [Color(0xFF2E4A2A), Color(0xFF6B5B3E)]),
                gap(10),
                tile('hyb', 'Hybrid', Icons.layers, const [Color(0xFF2E4A2A), Color(0xFF8A7650)]),
              ]),
              gap(16),
              mu('Map colours'),
              gap(6),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 'light', icon: Icon(Icons.light_mode_outlined), label: Text('Light')),
                  ButtonSegment(value: 'dark', icon: Icon(Icons.dark_mode_outlined), label: Text('Dark')),
                ],
                selected: {t},
                onSelectionChanged: (v) {
                  MapStyle.setTheme(v.first);
                  done();
                },
              ),
              gap(8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.terrain),
                title: const Text('Hills (3D terrain)'),
                subtitle: mu('Tilt the map with two fingers to see them', size: TS.s),
                value: MapStyle.terrain(),
                onChanged: (on) {
                  MapStyle.setTerrain(on);
                  a.cam(CamReq(tilt: on ? 55 : 0));
                  done();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.traffic_outlined),
                title: const Text('Live traffic'),
                subtitle: mu(Net.ttOn() ? 'Green = moving, orange / red = slow' : 'Needs internet and the TomTom service', size: TS.s),
                value: MapStyle.traffic(),
                onChanged: (v) {
                  if (!Net.ttOn()) {
                    a.toast('The traffic layer needs a TomTom key and internet');
                    return;
                  }
                  Store.lsSet('traffic', v ? 1 : null);
                  done();
                },
              ),
              if (hasKey) ...[
                gap(6),
                mu('Map source'),
                gap(6),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'osm', label: Text('OpenStreetMap')),
                    ButtonSegment(value: 'tomtom', label: Text('TomTom')),
                  ],
                  selected: {Net.prov() == 'tomtom' ? 'tomtom' : 'osm'},
                  onSelectionChanged: (v) {
                    Store.lsSet('prov', v.first);
                    Net.ttDown = 0;
                    done();
                    // the route comes from the same roads as the map: look it up again on the new map's roads
                    app.mapSourceChanged();
                  },
                ),
              ],
              gap(12),
              mu(Net.online
                  ? 'Map data: ${MapStyle.attribution(MapStyle.lyr())}'
                  : 'Offline: the map saved with “Save offline” is shown until you are back online.',
                  size: TS.s),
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

  /// Trip Mode on: places, visiting order, entry point. Off: plain A → B like Google Maps.
  Widget _tripChip() => FilterChip(
        tooltip: app.tripMode ? 'Trip Mode on: places to visit and the best order' : 'Trip Mode off: just the road, like Google Maps',
        avatar: Icon(app.tripMode ? Icons.luggage : Icons.luggage_outlined, size: 18, color: app.tripMode ? TG.mk : TG.mu),
        label: const Text('Trip mode'),
        labelStyle: const TextStyle(fontSize: TS.s, fontWeight: FontWeight.w600),
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        selected: app.tripMode,
        onSelected: (v) => app.setTripMode(v),
      );

  Widget _searchBar(BuildContext context) {
    final a = app;
    final wide = isWide(context);
    final pad = EdgeInsets.fromLTRB(10, 10, 10, wide ? 4 : 10);
    if (barMin) {
      final s = a.q0Ctrl.text.trim(), d = a.qCtrl.text.trim();
      return Padding(
        padding: pad,
        child: Material(
          color: TG.card,
          elevation: wide ? 0 : 6,
          borderRadius: BorderRadius.circular(28),
          child: InkWell(
            borderRadius: BorderRadius.circular(28),
            onTap: () => _setBar(false),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
              child: Row(children: [
                Icon(Icons.search, color: TG.mu),
                gap(10),
                Expanded(
                    child: Text(d.isNotEmpty ? (s.isNotEmpty ? '$s → $d' : d) : 'Where to?',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w600, color: d.isNotEmpty ? TG.tx : TG.mu))),
                _tripChip(),
                ProfileButton(),
              ]),
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: pad,
      child: Material(
        color: TG.card,
        elevation: wide ? 0 : 6,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 4, 4),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              const Padding(padding: EdgeInsets.symmetric(horizontal: 6), child: Icon(Icons.trip_origin, size: 18, color: TG.rt)),
              Expanded(
                  child: AcField(
                      ctrl: a.q0Ctrl,
                      hint: 'Start (e.g. Dharmapuri or My location)',
                      onPick: (_) {
                        if (a.qCtrl.text.trim().isNotEmpty && !a.busy) a.search();
                      },
                      onSubmit: a.search)),
              IconButton(tooltip: 'Swap start and destination', onPressed: a.swap, icon: const Icon(Icons.swap_vert)),
            ]),
            // stops: drag the handle to change their order
            if (a.stp.isNotEmpty)
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: a.stp.length,
                onReorder: (from, to) {
                  if (to > from) to--;
                  if (to != from) a.moveStop(from, to);
                },
                itemBuilder: (context, i) => Padding(
                  key: ObjectKey(a.stp[i]),
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    ReorderableDragStartListener(
                      index: i,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Tooltip(message: 'Drag to reorder', child: Icon(Icons.drag_indicator, color: TG.mu)),
                      ),
                    ),
                    CircleAvatar(
                        radius: 11,
                        backgroundColor: TG.rt.withValues(alpha: .15),
                        child: Text(String.fromCharCode(66 + i),
                            style: const TextStyle(color: TG.rt, fontWeight: FontWeight.w700, fontSize: TS.xs))),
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
                    IconButton(tooltip: 'Remove this stop', onPressed: () => a.removeStop(i), icon: const Icon(Icons.close, size: 20)),
                  ]),
                ),
              ),
            gap(6),
            Row(children: [
              Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Icon(Icons.place, size: 20, color: TG.coral)),
              Expanded(
                  child: AcField(
                      ctrl: a.qCtrl,
                      hint: 'Destination (e.g. Yercaud)',
                      onPick: (_) {
                        if (!a.busy) a.search();
                      },
                      onSubmit: a.search)),
              gap(6),
              FilledButton(onPressed: a.busy ? null : a.search, child: a.busy ? spin(16) : const Text('Go')),
              gap(4),
            ]),
            Row(children: [
              IconButton(
                  tooltip: a.stp.length >= 5 ? 'Up to 5 stops' : 'Add a stop',
                  onPressed: a.stp.length >= 5 ? null : a.addStop,
                  icon: const Icon(Icons.add_circle_outline)),
              IconButton(
                tooltip: a.picking ? 'Tap the map to set the start (tap here to cancel)' : 'Choose the start on the map',
                isSelected: a.picking,
                onPressed: () {
                  a.picking = !a.picking;
                  a.notify();
                },
                icon: const Icon(Icons.edit_location_alt_outlined),
                selectedIcon: Icon(Icons.edit_location_alt, color: TG.mk),
              ),
              _tripChip(),
              const Spacer(),
              IconButton(
                  tooltip: 'Clear the map',
                  onPressed: () async {
                    if (await uiConfirm(context, 'Clear the map?',
                        'This clears the map and the search boxes. Your saved trips, visited places and history are kept.', 'Clear')) {
                      a.reset();
                    }
                  },
                  icon: const Icon(Icons.restart_alt)),
              IconButton(
                  tooltip: 'Hide search', onPressed: () => _setBar(true), icon: const Icon(Icons.expand_less)),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// A place name tapped on the map.
class _PickCard extends StatelessWidget {
  final ({String n, String kind, LL ll}) p;
  const _PickCard(this.p, {super.key});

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
              Text(p.n, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: TS.l)),
              if (kind.isNotEmpty || far.isNotEmpty) mu([kind, far].where((x) => x.isNotEmpty).join(' · '), size: 12.5),
            ]),
          ),
          gap(6),
          FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: TG.rt),
              onPressed: a.busy ? null : a.routeToPick,
              icon: const Icon(Icons.directions, size: 18),
              label: const Text('Route')),
          // a dropped pin or a name on the map: suggest it as a tourist place
          IconButton(
              tooltip: 'Suggest a place here',
              onPressed: () {
                a.clearPick();
                a.sugPage = false;
                a.sugMode = true;
                a.pinPt = Pin(p.ll.a, p.ll.o);
                a.cam(CamReq(center: p.ll, zoom: 16));
                a.notify();
              },
              icon: const Icon(Icons.add_location_alt_outlined, size: 20)),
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
                  FilledButton.icon(
                      onPressed: () {
                        a.pinPt = null;
                        a.go('admin');
                      },
                      icon: const Icon(Icons.arrow_back, size: 18),
                      label: const Text('Back to Admin')),
                  OutlinedButton(
                      onPressed: () {
                        a.pinPt = null;
                        a.notify();
                      },
                      child: const Text('Close')),
                ]),
              ])
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(Icons.add_location_alt_outlined, size: 20, color: TG.mk),
                  gap(8),
                  const Text('Suggest a place', style: TextStyle(fontWeight: FontWeight.w700)),
                ]),
                mu(busy
                    ? 'Getting your location…'
                    : info.isNotEmpty
                        ? info
                        : p != null
                            ? 'Pin at ${p.a.toStringAsFixed(5)}, ${p.o.toStringAsFixed(5)} — tap the map again to move it.'
                            : 'Tap the map exactly where the place is, or use your live location.'),
                gap(6),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  OutlinedButton.icon(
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
                      icon: const Icon(Icons.my_location, size: 18),
                      label: const Text('My location')),
                  FilledButton(onPressed: p == null ? null : () => openSuggest(context), child: const Text('Next')),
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

/// Shown while another road to the destination is taken: the route icon travels along a little road
/// (a dashed line), with what is being done written under it.
class RerouteCard extends StatefulWidget {
  final String text;
  const RerouteCard(this.text, {super.key});
  @override
  State<RerouteCard> createState() => _RerouteCardState();
}

class _RerouteCardState extends State<RerouteCard> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))
    ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Colors.black26,
        child: Center(
          child: Container(
            margin: const EdgeInsets.all(32),
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
            constraints: const BoxConstraints(maxWidth: 340),
            decoration: BoxDecoration(
                color: TG.card,
                borderRadius: BorderRadius.circular(22),
                boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 18, offset: Offset(0, 6))]),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                height: 44,
                width: 200,
                child: AnimatedBuilder(
                  animation: _c,
                  builder: (context, _) {
                    final t = Curves.easeInOut.transform(_c.value);
                    return Stack(alignment: Alignment.centerLeft, children: [
                      // the road
                      Positioned(
                          left: 0,
                          right: 0,
                          child: Row(children: [
                            for (var i = 0; i < 12; i++)
                              Expanded(
                                  child: Container(
                                      height: 4,
                                      margin: const EdgeInsets.symmetric(horizontal: 3),
                                      decoration: BoxDecoration(
                                          color: i / 12 < t ? TG.rt : TG.bd, borderRadius: BorderRadius.circular(2)))),
                          ])),
                      // travelling along it
                      Positioned(
                        left: t * 170,
                        child: Container(
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(color: TG.rt, shape: BoxShape.circle),
                          child: const Icon(Icons.alt_route, color: Colors.white, size: 20),
                        ),
                      ),
                    ]);
                  },
                ),
              ),
              gap(12),
              const Text('Rerouting…', style: TextStyle(fontSize: TS.l, fontWeight: FontWeight.w800)),
              gap(4),
              mu(widget.text, size: 13),
            ]),
          ),
        ),
      );
}

/// "Updating your trip…" in the middle of the map while the trip's places are worked out again after a change.
/// Shown only when the work takes longer than a moment (quick updates don't flash it), and it never blocks the map.
class BusyCard extends StatefulWidget {
  final bool on;
  final String what;
  const BusyCard({super.key, required this.on, this.what = ''});
  @override
  State<BusyCard> createState() => _BusyCardState();
}

class _BusyCardState extends State<BusyCard> {
  bool shown = false;
  Timer? _t;

  void _sync() {
    _t?.cancel();
    if (widget.on && !shown) {
      _t = Timer(const Duration(milliseconds: 450), () {
        if (mounted && widget.on) setState(() => shown = true);
      });
    } else if (!widget.on && shown) {
      // stay a moment: the next step often starts right after this one ends
      _t = Timer(const Duration(milliseconds: 300), () {
        if (mounted && !widget.on) setState(() => shown = false);
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(BusyCard old) {
    super.didUpdateWidget(old);
    if (old.on != widget.on) _sync();
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        child: !shown
            ? const SizedBox.shrink()
            : Center(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                  constraints: const BoxConstraints(maxWidth: 260),
                  decoration: BoxDecoration(
                      color: TG.card,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 18, offset: Offset(0, 6))]),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const SizedBox(width: 36, height: 36, child: CircularProgressIndicator(strokeWidth: 3)),
                    gap(12),
                    const Text('Updating your trip…', style: TextStyle(fontSize: TS.l, fontWeight: FontWeight.w700)),
                    gap(4),
                    if (widget.what.isNotEmpty) mu(widget.what, size: 12),
                  ]),
                ),
              ),
      );
}
