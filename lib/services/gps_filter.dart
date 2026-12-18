import 'dart:math' as math;

/// Smooths GPS fixes with a small Kalman filter, so the arrow does not jump around at walking speed, under trees
/// or in a ghat-road cutting.
///
/// Each fix comes with its accuracy (metres). Between fixes the uncertainty grows with how fast you can move
/// ([q] metres per second), so at driving speed new fixes are followed almost at once (no lag), while at walking
/// speed a noisy fix only nudges the position.
class GpsKalman {
  double? _a, _o; // filtered latitude / longitude
  double _var = -1; // uncertainty (m²); < 0: nothing yet
  int _t = 0; // time of the last fix (ms)

  /// The last smoothed point, or null before the first fix.
  ({double a, double o})? get value => _a == null ? null : (a: _a!, o: _o!);

  void reset() {
    _a = null;
    _o = null;
    _var = -1;
  }

  /// Adds a fix and returns the smoothed point. [acc]: accuracy in metres; [speed]: m/s (0 when unknown);
  /// [tMs]: time of the fix.
  ({double a, double o}) add(double a, double o, double acc, double speed, int tMs) {
    final r = math.max(acc, 3.0);
    final a0 = _a, o0 = _o;
    // start (again) from this fix: the first one, after a long gap, or after a jump no filter should smooth away
    if (a0 == null || o0 == null || _var < 0 || tMs - _t > 30000 || _metres(a0, o0, a, o) > 200 + r * 2) {
      _a = a;
      _o = o;
      _var = r * r;
      _t = tMs;
      return (a: a, o: o);
    }
    final dt = math.max(0, tMs - _t) / 1000.0;
    _t = tMs;
    // how far you could have moved since the last fix
    final q = 3.0 + speed * 1.5;
    _var += dt * q * q;
    final k = _var / (_var + r * r);
    _a = a0 + k * (a - a0);
    _o = o0 + k * (o - o0);
    _var = (1 - k) * _var;
    return (a: _a!, o: _o!);
  }

  static double _metres(double a1, double o1, double a2, double o2) {
    final y = (a2 - a1) * 110540.0, x = (o2 - o1) * 111320.0 * math.cos(a1 * math.pi / 180);
    return math.sqrt(x * x + y * y);
  }
}
