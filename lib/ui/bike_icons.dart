import 'package:flutter/material.dart';

import '../core/store.dart';
import 'common.dart';

/// The bike shown on the map while navigating by bike / motorcycle: one of the 3D riders, or the simple top view.
class BikeIcons {
  /// key, picture, name. The map registers each picture as 'nav-bike-<key>'.
  static const all = [
    ('b1', 'assets/vehicles/bike_black.png', 'Black'),
    ('b2', 'assets/vehicles/bike_red.png', 'Red'),
    ('b3', 'assets/vehicles/bike_green.png', 'Green'),
    ('b4', 'assets/vehicles/bike_white.png', 'White'),
  ];

  /// The chosen bike: 'b1'…'b4', or 'simple' (the old top view). Default: the black rider.
  static String get chosen {
    final v = Store.ls('bikeIcon')?.toString();
    return v == 'simple' || all.any((x) => x.$1 == v) ? v! : 'b1';
  }

  static set chosen(String v) => Store.lsSet('bikeIcon', v);

  /// The map icon name for the chosen bike.
  static String mapIcon() => chosen == 'simple' ? 'nav-bike' : 'nav-bike-$chosen';
}

/// "Bike icon" in Voice & navigation: the four riders and the simple one. The chosen rider floats gently with its
/// ring glowing, like on the map.
class BikeIconPicker extends StatefulWidget {
  const BikeIconPicker({super.key});
  @override
  State<BikeIconPicker> createState() => _BikeIconPickerState();
}

class _BikeIconPickerState extends State<BikeIconPicker> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _pick(String k) {
    BikeIcons.chosen = k;
    setState(() {});
    app.notify(); // the map changes the bike at once while navigating
  }

  Widget _tile(String k, String? pic, String name) {
    final on = BikeIcons.chosen == k;
    return GestureDetector(
      onTap: () => _pick(k),
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, child) {
          final t = Curves.easeInOut.transform(_c.value);
          return Container(
            width: 92,
            margin: const EdgeInsets.only(right: 8),
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
            decoration: BoxDecoration(
              color: on ? TG.soft : TG.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: on ? TG.rt : TG.bd, width: on ? 2 : 1),
              boxShadow: on ? [BoxShadow(color: TG.rt.withValues(alpha: .18 + .22 * t), blurRadius: 8 + 10 * t)] : null,
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              // the chosen one floats a little, as if riding
              Transform.translate(offset: Offset(0, on ? -3 * t : 0), child: Transform.scale(scale: on ? 1 + .04 * t : 1, child: child)),
              gap(4),
              Text(name, style: TextStyle(fontSize: TS.s, fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
            ]),
          );
        },
        child: SizedBox(
          width: 72,
          height: 72,
          child: pic != null
              ? Image.asset(pic, fit: BoxFit.contain, filterQuality: FilterQuality.medium)
              : Icon(Icons.two_wheeler, size: 44, color: TG.rt),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 120,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final b in BikeIcons.all) _tile(b.$1, b.$2, b.$3),
          _tile('simple', null, 'Simple'),
        ]),
      );
}
