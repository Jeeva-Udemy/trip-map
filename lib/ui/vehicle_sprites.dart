import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart';

/// The car / bike shown while navigating: one picture sheet per vehicle (assets/vehicles/NAME_3d.webp) with its 3D
/// model (built from the reference sheet) seen from every side. Made with tool/vehicles/from_sheet.py.
class VehicleSprites {
  static const cols = 10, count = 76;

  /// Turned at most [_near] degrees from straight ahead: a picture every [_step] degrees; further round: every 10.
  static const _near = 48, _step = 2;

  /// The largest lean of a bike, and how far the camera may lag behind a turn (degrees).
  static const maxLean = 24.0, maxYaw = 45.0;

  static bool isBike(String v) => v.startsWith('bike');

  /// Size of one picture in the sheet (pixels).
  static int cellW(bool bike) => bike ? 256 : 352;
  static int cellH(bool bike) => bike ? 256 : 208;

  /// Width of a picture on the screen (points).
  static double width(String v) => isBike(v) ? 108 : 158;

  /// The point of the picture that stands on your position (0..1 from the left / top): under the vehicle, so that
  /// the blue route ahead comes out from behind it and only grey road shows around the back tyres.
  static Offset ground(String v) => Offset(.5, isBike(v) ? .690 : .644);

  /// Where a bike's back tyre touches the road (0..1 from the top of the picture).
  static const _tyre = .860;

  /// The pictures for a vehicle turned [yaw] degrees (+ = right) and how strong each one is drawn: two neighbours are
  /// mixed, so it doesn't turn in steps.
  static List<({int cell, double alpha})> frames(double yaw) {
    final y = (yaw + 540) % 360 - 180; // -180..180
    if (y.abs() > _near + 1) {
      final far = (((y + 360) % 360) / 10).round().clamp(5, 31); // 50, 60 … 310 degrees
      return [(cell: count - 27 + far - 5, alpha: 1.0)];
    }
    const last = _near ~/ _step;
    final a = (y / _step).clamp(-last * 1.0, last * 1.0), i = a.floor(), mix = a - i;
    return [
      (cell: i + last, alpha: 1.0),
      if (mix > .02) (cell: i + 1 + last, alpha: mix),
    ];
  }

  static Rect _cell(bool bike, int i) {
    final w = cellW(bike) * 1.0, h = cellH(bike) * 1.0;
    return Rect.fromLTWH((i % cols) * w, (i ~/ cols) * h, w, h);
  }

  static final _sheets = <String, ui.Image>{};

  /// The sheet of [v] ('car_black', 'bike_red'…), read once.
  static Future<ui.Image> sheet(String v) async {
    final have = _sheets[v];
    if (have != null) return have;
    final data = await rootBundle.load('assets/vehicles/${v}_3d.webp');
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    final img = (await codec.getNextFrame()).image;
    codec.dispose();
    return _sheets[v] = img;
  }

  /// Draws [v], its picture [w] wide, standing at [at], turned [yaw] and leaning [lean] degrees. Nothing when its
  /// sheet is not read yet.
  static void paint(Canvas cv, String v, Offset at, double w, double yaw, double lean) {
    final img = _sheets[v];
    if (img == null) return;
    final bike = isBike(v), g = ground(v), h = w * cellH(bike) / cellW(bike);
    final dst = Rect.fromLTWH(-g.dx * w, -g.dy * h, w, h);
    final p = Paint()..filterQuality = FilterQuality.medium;
    cv.save();
    cv.translate(at.dx, at.dy);
    if (bike && lean != 0) {
      final tyre = (_tyre - g.dy) * h; // it leans over on its tyres
      cv.translate(0, tyre);
      cv.rotate(lean * math.pi / 180);
      cv.translate(0, -tyre);
    }
    for (final f in frames(yaw)) {
      p.color = Color.fromRGBO(0, 0, 0, f.alpha);
      cv.drawImageRect(img, _cell(bike, f.cell), dst, p);
    }
    cv.restore();
  }

  /// The vehicle turned [yaw] as a picture for the map itself, [scale] pixels per point, its place on the road in the
  /// middle.
  static Future<Uint8List> icon(String v, double scale, double yaw) async {
    await sheet(v);
    final w = width(v) * scale, n = (w * 1.7).round();
    final rec = ui.PictureRecorder();
    paint(Canvas(rec), v, Offset(n / 2, n / 2), w, yaw, 0);
    final pic = rec.endRecording();
    final img = await pic.toImage(n, n);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    pic.dispose();
    return png!.buffer.asUint8List();
  }
}

/// What the vehicle drawn over the map looks like right now. The map moves under it, so it stands perfectly still on
/// the screen and only turns and leans.
class VehiclePose extends ChangeNotifier {
  String? v; // null: not shown
  double yaw = 0, lean = 0;

  void set(String? v, double yaw, double lean) {
    if (v == this.v && (yaw - this.yaw).abs() < .02 && (lean - this.lean).abs() < .02) return;
    this.v = v;
    this.yaw = yaw;
    this.lean = lean;
    notifyListeners();
  }
}

class VehiclePainter extends CustomPainter {
  final VehiclePose pose;

  /// Where the map keeps your position on the screen.
  final Offset at;
  VehiclePainter(this.pose, this.at) : super(repaint: pose);

  @override
  void paint(Canvas canvas, Size size) {
    final v = pose.v;
    if (v != null) VehicleSprites.paint(canvas, v, at, VehicleSprites.width(v), pose.yaw, pose.lean);
  }

  @override
  bool shouldRepaint(VehiclePainter old) => old.at != at || old.pose != pose;
}
