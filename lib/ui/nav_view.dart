import 'package:flutter/material.dart';

import '../core/util.dart';
import 'common.dart';

/// Full-screen live navigation drawn over the map (like Google Maps):
/// next turn at the top, time / distance / arrival at the bottom, ✕ to go back to the map.
class NavOverlay extends StatelessWidget {
  const NavOverlay({super.key});

  static const _green = Color(0xFF0B8043), _amber = Color(0xFFB06000);

  /// "Keep left · Take the flyover" — which road to take at the next fork.
  static String hintText(String h, String mod) {
    final side = mod.contains('left') ? 'Keep left' : (mod.contains('right') ? 'Keep right' : '');
    final what = const {
          'flyover': '🌉 Take the flyover / bridge',
          'service': '🛣️ Take the service road',
          'main': '⬆️ Stay on the main road',
        }[h] ??
        '';
    return side.isNotEmpty && what.isNotEmpty ? '$side · $what' : what;
  }

  static const _laneArw = {
    'left': '↰',
    'sharp left': '↰',
    'slight left': '↖',
    'straight': '↑',
    'none': '↑',
    'slight right': '↗',
    'right': '↱',
    'sharp right': '↱',
    'uturn': '⤸',
  };

  /// Lane arrows: the lanes you can use are white, the others faded.
  static Widget _lanes(String s) {
    final ls = s.split('|');
    return Row(mainAxisSize: MainAxisSize.min, children: [
      for (var i = 0; i < ls.length; i++) ...[
        if (i > 0) Container(width: 1, height: 26, color: Colors.white24, margin: const EdgeInsets.symmetric(horizontal: 4)),
        Text(
          ls[i].replaceAll('*', '').split('+').map((x) => _laneArw[x] ?? '↑').toSet().join(),
          style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              height: 1.1,
              color: ls[i].endsWith('*') ? Colors.white : Colors.white.withValues(alpha: .35)),
        ),
      ],
    ]);
  }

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
                            style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700))),
                  ])
                : Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                    SizedBox(
                      width: 58,
                      child: Text(hasTurn ? t.navArrow : '↑',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontSize: 44, fontWeight: FontWeight.w700, height: 1)),
                    ),
                    gap(10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        if (t.navIn.isNotEmpty)
                          Text(t.navIn, style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800, height: 1.1)),
                        Text(hasTurn ? t.navText : 'You have no place left to visit on this trip',
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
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
                                      style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
                                ),
                            ]),
                          ),
                      ]),
                    ),
                  ]),
          ),
        ),
      ),
      // ---- speed + re-centre (bottom left) ----
      Positioned(
        left: 12,
        bottom: 150,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (t.spd > 1)
            Container(
              width: 62,
              height: 62,
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                  color: TG.card, shape: BoxShape.circle, border: Border.all(color: TG.bd, width: 2), boxShadow: const [BoxShadow(blurRadius: 6, color: Colors.black38)]),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text('${(t.spd * 3.6).round()}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, height: 1)),
                mu('km/h', size: 10),
              ]),
            ),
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
                      ? mu(waiting ? 'Starting navigation…' : 'Tap ✕ to go back to the map')
                      : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                          Text(fmt(t.remMin.isFinite ? t.remMin : 0),
                              style: TextStyle(color: TG.ok, fontSize: 24, fontWeight: FontWeight.w800, height: 1.1)),
                          gap(2),
                          Text(
                              '${dist(t.remKm * 1000)} · ${_clock(DateTime.now().add(Duration(minutes: (t.remMin.isFinite ? t.remMin : 0).round())))}',
                              style: TextStyle(color: TG.mu, fontSize: 14)),
                          if (t.navTo.isNotEmpty)
                            Text('to ${t.navTo}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: TG.mu, fontSize: 13)),
                        ]),
                ),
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
