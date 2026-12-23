import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show rootBundle;

/// The 3D car / bike shown while navigating: one picture sheet per vehicle (assets/vehicles/NAME_3d.webp) with the
/// vehicle seen from behind and above, turned to every side — and for the bike also leaning into the bend. The map
/// shows the picture that fits the direction at each moment, so the vehicle turns and leans like a real one.
/// The sheets are made with tool/vehicles/render.py.
class VehicleSprites {
  static const cellW = 256, cellH = 224, cols = 10;

  /// Degrees: small steps while driving ahead (turning a little left / right), larger ones to the sides.
  static const _near = [-30, -25, -20, -15, -10, -5, 0, 5, 10, 15, 20, 25, 30];
  static const _leans = [-24, -12, 0, 12, 24];

  /// How far below the middle of a picture the vehicle stands on the road (pixels).
  static const groundCar = 23.0, groundBike = 53.2;

  /// The largest lean there is a picture for.
  static const maxLean = 24.0;

  /// (direction, lean) of every picture in the sheet, in order.
  static List<(int, int)> frames(bool bike) => [
        for (final l in bike ? _leans : const [0])
          for (final y in _near) (y, l),
        for (var y = 40; y <= 320; y += 10) (y, 0),
      ];

  static String _name(String v, int yaw, int lean) => 'v3-$v-$yaw-$lean';

  /// The picture of [v] for a vehicle turned [yaw] degrees from straight up on the screen (+ = right) and leaning
  /// [lean] degrees, and how much to turn that picture to make up the small rest.
  static ({String icon, double rot}) pick(String v, double yaw, double lean) {
    final y = (yaw + 540) % 360 - 180; // -180..180
    if (y.abs() <= 35) {
      final fy = ((y / 5).round() * 5).clamp(-30, 30);
      final bike = v.startsWith('bike');
      final fl = bike ? ((lean / 12).round() * 12).clamp(-24, 24) : 0;
      return (icon: _name(v, fy, fl), rot: (y - fy) * .6 + (bike ? (lean - fl) * .9 : 0));
    }
    final far = (((y + 360) % 360) / 10).round() * 10;
    return (icon: _name(v, far.clamp(40, 320), 0), rot: 0);
  }

  /// Cuts the sheet of [v] ('car_black', 'bike_red'…) into its pictures and gives each one to [add].
  static Future<void> load(String v, Future<void> Function(String name, Uint8List png) add) async {
    final data = await rootBundle.load('assets/vehicles/${v}_3d.webp');
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    final sheet = (await codec.getNextFrame()).image;
    codec.dispose();
    // a browser counts these pixels as screen points (2–3 pixels on a phone): half the size there
    const k = kIsWeb ? .5 : 1.0;
    final w = (cellW * k).round(), h = (cellH * k).round();
    try {
      final f = frames(v.startsWith('bike'));
      for (var i = 0; i < f.length; i++) {
        final rec = ui.PictureRecorder();
        ui.Canvas(rec).drawImageRect(
            sheet,
            ui.Rect.fromLTWH((i % cols) * cellW * 1.0, (i ~/ cols) * cellH * 1.0, cellW * 1.0, cellH * 1.0),
            ui.Rect.fromLTWH(0, 0, w * 1.0, h * 1.0),
            ui.Paint()..filterQuality = ui.FilterQuality.medium);
        final pic = rec.endRecording();
        final img = await pic.toImage(w, h);
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        img.dispose();
        pic.dispose();
        if (png != null) await add(_name(v, f[i].$1, f[i].$2), png.buffer.asUint8List());
      }
    } finally {
      sheet.dispose();
    }
  }
}
