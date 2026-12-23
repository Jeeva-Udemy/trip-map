import 'package:flutter/material.dart';

import '../core/store.dart';
import 'common.dart';

/// The vehicle shown on the map while navigating: one of the 3D ones (it turns and, a bike, leans with the road, see
/// vehicle_sprites.dart), or the simple top view. Map icon: `nav-bike-KEY` / `nav-car-KEY`.
class VehicleIcons {
  /// key, picture, name
  static const bikes = [
    ('b1', 'assets/vehicles/bike_black.png', 'Stealth charcoal'),
    ('b4', 'assets/vehicles/bike_white.png', 'White & red'),
    ('b3', 'assets/vehicles/bike_green.png', 'Matte green'),
    ('b5', 'assets/vehicles/bike_blue.png', 'Electric blue'),
    ('b6', 'assets/vehicles/bike_orange.png', 'Sunset orange'),
    ('b2', 'assets/vehicles/bike_red.png', 'Red'),
  ];
  static const cars = [
    ('c1', 'assets/vehicles/car_black.png', 'Stealth black'),
    ('c2', 'assets/vehicles/car_white.png', 'White & red'),
    ('c3', 'assets/vehicles/car_blue.png', 'Deep blue'),
    ('c4', 'assets/vehicles/car_green.png', 'Teal green'),
    ('c5', 'assets/vehicles/car_yellow.png', 'Racing yellow'),
  ];

  static List<(String, String, String)> of(String kind) => kind == 'car' ? cars : bikes;
  static String _key(String kind) => kind == 'car' ? 'carIcon' : 'bikeIcon';

  /// The chosen picture for 'bike' or 'car': its key, or 'simple' (the old top view). Default: the first one.
  static String chosen(String kind) {
    final v = Store.ls(_key(kind))?.toString();
    final l = of(kind);
    return v == 'simple' || l.any((x) => x.$1 == v) ? v! : l.first.$1;
  }

  static void choose(String kind, String v) => Store.lsSet(_key(kind), v);

  /// The map icon for [kind] ('bike' or 'car').
  static String mapIcon(String kind) {
    final c = chosen(kind);
    return c == 'simple' ? 'nav-$kind' : 'nav-$kind-$c';
  }
}

/// "Bike icon" / "Car icon" in Voice & navigation. The chosen one floats gently, its tile glowing.
class VehicleIconPicker extends StatefulWidget {
  final String kind; // 'bike' | 'car'
  const VehicleIconPicker(this.kind, {super.key});
  @override
  State<VehicleIconPicker> createState() => _VehicleIconPickerState();
}

class _VehicleIconPickerState extends State<VehicleIconPicker> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _pick(String k) {
    VehicleIcons.choose(widget.kind, k);
    setState(() {});
    app.notify(); // the map changes the vehicle at once while navigating
  }

  Widget _tile(String k, String? pic, String name) {
    final on = VehicleIcons.chosen(widget.kind) == k;
    return GestureDetector(
      onTap: () => _pick(k),
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, child) {
          final t = Curves.easeInOut.transform(_c.value);
          return Container(
            width: 96,
            margin: const EdgeInsets.only(right: 8),
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
            decoration: BoxDecoration(
              color: on ? TG.soft : TG.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: on ? TG.rt : TG.bd, width: on ? 2 : 1),
              boxShadow: on ? [BoxShadow(color: TG.rt.withValues(alpha: .18 + .22 * t), blurRadius: 8 + 10 * t)] : null,
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              // the chosen one floats a little, as if on the move
              Transform.translate(offset: Offset(0, on ? -3 * t : 0), child: Transform.scale(scale: on ? 1 + .04 * t : 1, child: child)),
              gap(4),
              Text(name,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: TS.s, fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
            ]),
          );
        },
        child: SizedBox(
          width: 72,
          height: 72,
          child: pic != null
              ? Image.asset(pic, fit: BoxFit.contain, filterQuality: FilterQuality.medium)
              : Icon(widget.kind == 'car' ? Icons.directions_car : Icons.two_wheeler, size: 44, color: TG.rt),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 138, // names of two lines
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final v in VehicleIcons.of(widget.kind)) _tile(v.$1, v.$2, v.$3),
          _tile('simple', null, 'Simple'),
        ]),
      );
}
