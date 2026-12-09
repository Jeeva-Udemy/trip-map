import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The "Next stop: X · 25 min" widget on the Android home screen (added by tool/setup_platforms.sh:
/// NextStopWidget.kt draws it, MainActivity.kt receives the text on the "tour_guide/widget" channel).
/// No plugin is used. Elsewhere (web, iOS) this does nothing.
class NextStopWidget {
  static const _ch = MethodChannel('tour_guide/widget');

  static String _last = '';
  static int _t = 0;

  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Shows [title] / [sub] on the widget. Unchanged text is not sent again, and while navigating the
  /// time left is refreshed at most every 30 s (the widget is not a live screen).
  static Future<void> update(String title, String sub, {bool force = false}) async {
    if (!supported) return;
    final k = '$title|$sub';
    if (k == _last) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && title == _last.split('|').first && now - _t < 30000) return;
    _last = k;
    _t = now;
    try {
      await _ch.invokeMethod('update', {'title': title, 'sub': sub});
    } catch (_) {}
  }
}
