import 'dart:collection';
import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'config.dart';

/// The last 300 log lines (debugPrint goes here too). Sent with support messages and crash reports, so a report
/// shows what happened just before.
class Log {
  static final _buf = ListQueue<String>();
  static const _max = 300;

  static void add(String m) {
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    _buf.add('${two(t.hour)}:${two(t.minute)}:${two(t.second)} ${m.length > 400 ? '${m.substring(0, 400)}…' : m}');
    while (_buf.length > _max) {
      _buf.removeFirst();
    }
  }

  /// The newest lines, at most [chars] characters.
  static String tail([int chars = 6000]) {
    final out = <String>[];
    var n = 0;
    for (final l in _buf.toList().reversed) {
      if (n + l.length + 1 > chars) break;
      out.add(l);
      n += l.length + 1;
    }
    return out.reversed.join('\n');
  }

  /// Catches every Flutter / Dart error and reports it to the backend (at most 5 per run, the same error once).
  static void install({required String Function() backend, required String? Function() token, required String Function() device}) {
    final orig = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) {
      if (m != null) add(m);
      orig(m, wrapWidth: wrapWidth);
    };
    final prev = FlutterError.onError;
    FlutterError.onError = (d) {
      prev?.call(d);
      report(d.exception, d.stack, backend(), token(), device());
    };
    PlatformDispatcher.instance.onError = (e, st) {
      report(e, st, backend(), token(), device());
      return true; // handled: keep the app running
    };
  }

  static final _sent = <String>{};
  static Future<void> report(Object e, StackTrace? st, String url, String? tok, String device) async {
    add('ERROR $e');
    final key = '$e'.split('\n').first;
    if (url.isEmpty || kDebugMode || _sent.length >= 5 || !_sent.add(key)) return;
    try {
      await http
          .post(Uri.parse(url),
              headers: {'Content-Type': 'text/plain;charset=utf-8'},
              body: jsonEncode({
                'action': 'crash',
                'token': tok,
                'ver': AppInfo.version,
                'device': device,
                'error': '$e',
                'stack': '${st ?? ''}',
                'log': tail(),
              }))
          .timeout(const Duration(seconds: 15));
    } catch (_) {}
  }
}
