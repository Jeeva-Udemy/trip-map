import 'package:flutter/material.dart';

import '../core/util.dart';
import '../services/hazards.dart';
import '../services/live_share.dart';
import '../services/voice.dart';
import 'common.dart';
import 'nav_extras_ui.dart';

/// Full-screen live navigation drawn over the map (like Google Maps):
/// next turn at the top, time / distance / arrival at the bottom, ✕ to go back to the map.
class NavOverlay extends StatelessWidget {
  const NavOverlay({super.key});

  static const _green = Color(0xFF0B8043), _amber = Color(0xFFB06000);

  /// "Keep left · Take the flyover" — which road to take at the next fork.
  static String hintText(String h, String mod) {
    final side = mod.contains('left') ? 'Keep left' : (mod.contains('right') ? 'Keep right' : '');
    final what = const {
          'flyover': 'Take the flyover / bridge',
          'service': 'Take the service road',
          'main': 'Stay on the main road',
        }[h] ??
        '';
    return side.isNotEmpty && what.isNotEmpty ? '$side · $what' : what;
  }

  /// Turn arrows (worked out as text by the navigation logic) drawn as Material icons: sharp and the same everywhere.
  static IconData turnIcon(String a) => const {
        '↰': Icons.turn_left,
        '↱': Icons.turn_right,
        '↖': Icons.turn_slight_left,
        '↗': Icons.turn_slight_right,
        '⤸': Icons.u_turn_left,
        '⟳': Icons.roundabout_left,
        '⟲': Icons.sync,
        '🏁': Icons.sports_score,
        '↑': Icons.straight,
      }[a] ??
      Icons.straight;

  static const _laneIc = {
    'left': Icons.turn_left,
    'sharp left': Icons.turn_sharp_left,
    'slight left': Icons.turn_slight_left,
    'straight': Icons.straight,
    'none': Icons.straight,
    'slight right': Icons.turn_slight_right,
    'right': Icons.turn_right,
    'sharp right': Icons.turn_sharp_right,
    'uturn': Icons.u_turn_left,
  };

  /// Hazards reported by drivers, as icons.
  static const hazardIc = {
    'breaker': Icons.speed,
    'pothole': Icons.report_problem_outlined,
    'police': Icons.local_police_outlined,
    'accident': Icons.car_crash_outlined,
    'flood': Icons.flood_outlined,
    'other': Icons.warning_amber_rounded,
  };

  /// Lane arrows: the lanes you can use are white, the others faded.
  static Widget _lanes(String s) {
    final ls = s.split('|');
    return Row(mainAxisSize: MainAxisSize.min, children: [
      for (var i = 0; i < ls.length; i++) ...[
        if (i > 0) Container(width: 1, height: 26, color: Colors.white24, margin: const EdgeInsets.symmetric(horizontal: 4)),
        for (final ic in ls[i].replaceAll('*', '').split('+').map((x) => _laneIc[x] ?? Icons.straight).toSet())
          Icon(ic, size: 26, color: ls[i].endsWith('*') ? Colors.white : Colors.white.withValues(alpha: .35)),
      ],
    ]);
  }

  static Widget _btn(IconData ic, String tip, VoidCallback f, {Color? color, VoidCallback? long}) => Material(
        color: TG.card,
        shape: const CircleBorder(),
        elevation: 6,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: f,
          onLongPress: long,
          child: Tooltip(
            message: tip,
            child: Padding(padding: const EdgeInsets.all(12), child: Icon(ic, color: color ?? TG.tx, size: 24)),
          ),
        ),
      );

  String _clock(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'am' : 'pm'}';
  }

  @override
  Widget build(BuildContext context) {
    final a = app, t = a.trk;
    final waiting = t.pos == null;
    final hasTurn = t.navText.isNotEmpty;
    final top = MediaQuery.of(context).padding.top;
    return Stack(children: [
      // ---- next turn ----
      Positioned(
        left: 10,
        right: 10,
        top: top + 10,
        child: Material(
          color: t.navOff ? _amber : _green,
          elevation: 8,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: waiting
                ? Row(children: [
                    const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white)),
                    gap(14),
                    const Expanded(
                        child: Text('Getting your location…',
                            style: TextStyle(color: Colors.white, fontSize: TS.xxl, fontWeight: FontWeight.w700))),
                  ])
                : Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                    SizedBox(
                      width: 58,
                      child: Icon(turnIcon(hasTurn ? t.navArrow : '↑'), color: Colors.white, size: 52),
                    ),
                    gap(10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        if (t.navIn.isNotEmpty)
                          Text(t.navIn, style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800, height: 1.1)),
                        Text(hasTurn ? t.navText : 'You have no place left to visit on this trip',
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: TS.xl, fontWeight: FontWeight.w600)),
                        // flyover / service road + lanes (like Google Maps)
                        if (hasTurn && (t.navHint.isNotEmpty || t.navLanes.isNotEmpty))
                          Container(
                            margin: const EdgeInsets.only(top: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(10)),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                              if (t.navLanes.isNotEmpty) _lanes(t.navLanes),
                              if (t.navHint.isNotEmpty)
                                Padding(
                                  padding: EdgeInsets.only(top: t.navLanes.isNotEmpty ? 4 : 0),
                                  child: Text(hintText(t.navHint, t.navMod),
                                      style: const TextStyle(color: Colors.white, fontSize: TS.l, fontWeight: FontWeight.w700)),
                                ),
                            ]),
                          ),
                        if (t.offline)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Row(children: [
                              Icon(Icons.cloud_off_outlined, size: 16, color: Colors.white.withValues(alpha: .85)),
                              gap(6),
                              Expanded(
                                child: Text('Route worked out offline, on the roads saved on your phone',
                                    style: TextStyle(color: Colors.white.withValues(alpha: .85), fontSize: TS.m)),
                              ),
                            ]),
                          ),
                      ]),
                    ),
                  ]),
          ),
        ),
      ),
      // ---- a reported hazard ahead (speed breaker, pothole, police…) ----
      if (!waiting && t.hzType.isNotEmpty)
        Positioned(
          left: 10,
          right: 10,
          top: top + 132 + (t.navHint.isNotEmpty || t.navLanes.isNotEmpty ? 60 : 0),
          child: Material(
            color: const Color(0xFFFFF3E0),
            elevation: 6,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => openHazardVote(context, t.hzId),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(children: [
                  Icon(hazardIc[t.hzType] ?? Icons.warning_amber_rounded, color: const Color(0xFF8A4B00), size: 26),
                  gap(10),
                  Expanded(
                      child: Text('${(Hazards.kinds[t.hzType] ?? Hazards.kinds['other']!).$2} in ${dist(t.hzIn)}',
                          style: const TextStyle(color: Color(0xFF8A4B00), fontWeight: FontWeight.w800, fontSize: TS.l))),
                  const Text('reported', style: TextStyle(color: Color(0xFF8A4B00), fontSize: TS.s)),
                ]),
              ),
            ),
          ),
        ),
      // ---- a detour (petrol pump, charger…): back to the trip ----
      if (t.detour && !waiting)
        Positioned(
          left: 12,
          bottom: 100,
          child: SafeArea(
            top: false,
            child: ActionChip(
              avatar: const Icon(Icons.undo, size: 18),
              label: const Text('Resume trip'),
              onPressed: a.endDetour,
            ),
          ),
        ),
      // ---- voice, report, fuel, share live (right side) ----
      Positioned(
        right: 12,
        bottom: 150,
        child: Column(children: [
          ListenableBuilder(
            listenable: Voice.i,
            builder: (_, __) => _btn(Voice.i.on ? Icons.volume_up : Icons.volume_off, Voice.i.on ? 'Mute directions' : 'Speak directions',
                () {
              Voice.i.on = !Voice.i.on;
              a.toast(Voice.i.on ? 'Spoken directions on' : 'Spoken directions off');
            }, long: () => openNavSettings(context)),
          ),
          gap(10),
          _btn(Icons.report_outlined, 'Report a speed breaker, pothole, police…', () => openReportHazard(context), color: TG.warn),
          gap(10),
          _btn(Icons.local_gas_station_outlined, 'Petrol pumps & EV chargers ahead', () => openFuelStops(context)),
          gap(10),
          ListenableBuilder(
            listenable: LiveShare.i,
            builder: (_, __) => _btn(Icons.share_location, LiveShare.i.on ? 'Sharing your live trip' : 'Share live trip (SOS)',
                () => openLiveShare(context),
                color: LiveShare.i.on ? TG.bad : null),
          ),
        ]),
      ),
      // ---- speed + re-centre (bottom left) ----
      Positioned(
        left: 12,
        bottom: 150,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (t.spd > 1 || t.limit > 0)
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (t.spd > 1)
                Container(
                  width: 62,
                  height: 62,
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                      color: t.over ? TG.bad : TG.card,
                      shape: BoxShape.circle,
                      border: Border.all(color: t.over ? TG.bad : TG.bd, width: 2),
                      boxShadow: const [BoxShadow(blurRadius: 6, color: Colors.black38)]),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Text('${(t.spd * 3.6).round()}',
                        style: TextStyle(fontSize: TS.xxl, fontWeight: FontWeight.w800, height: 1, color: t.over ? Colors.white : null)),
                    Text('km/h', style: TextStyle(fontSize: TS.xs, color: t.over ? Colors.white : TG.mu)),
                  ]),
                ),
              // the speed limit, like a road sign
              if (t.limit > 0)
                Container(
                  width: 50,
                  height: 50,
                  margin: const EdgeInsets.only(left: 8, bottom: 10),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(color: const Color(0xFFD93025), width: 5),
                      boxShadow: const [BoxShadow(blurRadius: 6, color: Colors.black38)]),
                  child: Text('${t.limit}', style: const TextStyle(color: Colors.black, fontSize: TS.xl, fontWeight: FontWeight.w900)),
                ),
            ]),
          if (!t.follow && !waiting)
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: TG.card, foregroundColor: TG.rt, elevation: 6),
              onPressed: a.recentre, // follow you again, zoomed in
              icon: const Icon(Icons.navigation),
              label: const Text('Re-centre'),
            ),
        ]),
      ),
      // ---- time left, distance, arrival, ✕ ----
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: Material(
          color: TG.card,
          elevation: 16,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
              child: Row(children: [
                Material(
                  color: TG.soft,
                  shape: const CircleBorder(),
                  child: IconButton(
                    tooltip: 'Exit navigation',
                    iconSize: 28,
                    onPressed: a.exitNavigation,
                    icon: Icon(Icons.close, color: TG.coral),
                  ),
                ),
                gap(12),
                Expanded(
                  child: waiting || !hasTurn
                      ? mu(waiting ? 'Starting navigation…' : 'Tap close to go back to the map')
                      : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                          Text(fmt(t.remMin.isFinite ? t.remMin : 0),
                              style: TextStyle(color: TG.ok, fontSize: 24, fontWeight: FontWeight.w800, height: 1.1)),
                          gap(2),
                          Text(
                              '${dist(t.remKm * 1000)} · arrive ${_clock(DateTime.now().add(Duration(minutes: (t.remMin.isFinite ? t.remMin : 0).round())))}',
                              style: TextStyle(color: TG.mu, fontSize: TS.body)),
                          if (t.navTo.isNotEmpty)
                            Text('to ${t.navTo}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: TG.mu, fontSize: TS.m)),
                        ]),
                ),
                Material(
                  color: TG.soft,
                  shape: const CircleBorder(),
                  child: IconButton(
                    tooltip: 'Voice & navigation settings',
                    onPressed: () => openNavSettings(context),
                    icon: Icon(Icons.tune, color: TG.tx),
                  ),
                ),
                gap(6),
                Material(
                  color: TG.soft,
                  shape: const CircleBorder(),
                  child: IconButton(
                    tooltip: 'See the whole route',
                    onPressed: a.navOverview,
                    icon: Icon(Icons.zoom_out_map, color: TG.tx),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    ]);
  }
}
