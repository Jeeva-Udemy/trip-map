import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/util.dart';
import '../services/elevation.dart';
import '../services/net.dart';
import '../services/routing.dart';
import 'common.dart';
import 'nav_extras_ui.dart';

/// Route options under the routes: avoid tolls / highways / ferries (the routes are found again).
class AvoidChips extends StatefulWidget {
  const AvoidChips({super.key});
  @override
  State<AvoidChips> createState() => _AvoidChipsState();
}

class _AvoidChipsState extends State<AvoidChips> {
  @override
  Widget build(BuildContext context) {
    final av = Routing.avoid();
    Widget chip(String k, String label) => FilterChip(
          label: Text(label, style: const TextStyle(fontSize: TS.m)),
          selected: av.contains(k),
          onSelected: (v) {
            final n = {...av};
            v ? n.add(k) : n.remove(k);
            Routing.setAvoid(n);
            setState(() {});
            if (!Net.online) {
              app.toast('Saved — the routes change when you are back online');
              return;
            }
            app.refreshRoutes();
          },
        );
    final pf = Routing.pref();
    Widget pch(String k, String label, IconData ic) => ChoiceChip(
          avatar: Icon(ic, size: 18),
          showCheckmark: false,
          label: Text(label, style: const TextStyle(fontSize: TS.m)),
          selected: pf == k,
          onSelected: (_) {
            if (pf == k) return;
            Routing.setPref(k);
            setState(() {});
            if (!Net.online) {
              app.toast('Saved — the routes change when you are back online');
              return;
            }
            app.refreshRoutes();
          },
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        // which route comes first (the others are still listed above, the shortest one always among them)
        mu('Prefer', size: 12.5),
        pch('fast', 'Fastest', Icons.speed),
        pch('short', 'Shortest', Icons.straighten),
        pch('main', 'Main roads', Icons.add_road),
        const SizedBox(width: double.infinity, height: 2),
        mu('Avoid', size: 12.5),
        chip('toll', 'Tolls'),
        chip('motorway', 'Highways'),
        chip('ferry', 'Ferries'),
        ActionChip(
          avatar: const Icon(Icons.local_gas_station_outlined, size: 18),
          label: const Text('Fuel on the way', style: TextStyle(fontSize: TS.m)),
          onPressed: () => openFuelStops(context),
        ),
      ]),
    );
  }
}

/// Climb and descent along the chosen route, with a small height chart (bikers on ghat roads).
class ElevationCard extends StatefulWidget {
  final List<LL> pts;
  const ElevationCard(this.pts, {super.key});
  @override
  State<ElevationCard> createState() => _ElevationCardState();
}

class _ElevationCardState extends State<ElevationCard> {
  Profile? p;
  bool open = false, busy = false, failed = false;
  String sig = '';

  Future<void> _load() async {
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      p = await Elevation.of(widget.pts);
    } catch (_) {
      p = null;
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      failed = p == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = '${widget.pts.length}:${widget.pts.isNotEmpty ? widget.pts.last.a : 0}';
    if (s != sig) {
      sig = s;
      p = null;
      if (open) Future.microtask(_load);
    }
    final pr = p;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          onTap: () {
            setState(() => open = !open);
            if (open && p == null && !busy) _load();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(children: [
              const Icon(Icons.terrain, size: 20),
              gap(8),
              Expanded(
                  child: Text(
                      pr != null
                          ? 'Climb ${pr.climb.round()} m · descent ${pr.descent.round()} m · highest ${pr.top.round()} m'
                          : 'Elevation profile (climbs and descents)',
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: TS.m))),
              if (busy) spin(14) else Icon(open ? Icons.expand_less : Icons.expand_more, size: 20),
            ]),
          ),
        ),
        if (open && failed) mu(Net.online ? 'Could not get the heights right now.' : 'The elevation profile needs internet.', size: 12),
        if (open && pr != null)
          SizedBox(
            height: 90,
            width: double.infinity,
            child: CustomPaint(painter: _ProfilePainter(pr, TG.rt, TG.mu)),
          ),
        if (open && pr != null)
          Row(children: [
            mu('0 km', size: 11),
            const Spacer(),
            mu('${pr.km.last.toStringAsFixed(0)} km', size: 11),
          ]),
      ]),
    );
  }
}

class _ProfilePainter extends CustomPainter {
  final Profile p;
  final Color c, t;
  _ProfilePainter(this.p, this.c, this.t);

  @override
  void paint(Canvas cv, Size sz) {
    if (p.m.length < 2) return;
    final lo = p.low, hi = math.max(p.top, p.low + 20);
    final tot = p.km.last <= 0 ? 1.0 : p.km.last;
    Offset at(int i) => Offset(p.km[i] / tot * sz.width, sz.height - 14 - (p.m[i] - lo) / (hi - lo) * (sz.height - 20));
    final line = Path()..moveTo(at(0).dx, at(0).dy);
    for (var i = 1; i < p.m.length; i++) {
      line.lineTo(at(i).dx, at(i).dy);
    }
    final fill = Path.from(line)
      ..lineTo(sz.width, sz.height - 14)
      ..lineTo(0, sz.height - 14)
      ..close();
    cv.drawPath(fill, Paint()..color = c.withValues(alpha: .16));
    cv.drawPath(
        line,
        Paint()
          ..color = c
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    final tp = TextPainter(
        text: TextSpan(text: '${hi.round()} m', style: TextStyle(color: t, fontSize: TS.xs)), textDirection: TextDirection.ltr)
      ..layout();
    tp.paint(cv, const Offset(2, 0));
    final bp = TextPainter(
        text: TextSpan(text: '${lo.round()} m', style: TextStyle(color: t, fontSize: TS.xs)), textDirection: TextDirection.ltr)
      ..layout();
    bp.paint(cv, Offset(2, sz.height - 12));
  }

  @override
  bool shouldRepaint(covariant _ProfilePainter o) => o.p != p;
}
