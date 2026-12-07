import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/config.dart';
import '../core/store.dart';
import 'backend.dart';

class HttpErr implements Exception {
  final int code;
  /// The server's own reason, when it sent one ({"error": "..."}), e.g. "TomTom is not set up."
  final String why;
  HttpErr(this.code, [this.why = '']);
  @override
  String toString() => 'HTTP $code${why.isNotEmpty ? ' ($why)' : ''}';
}

String _why(http.Response r) {
  try {
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    if (j is Map && j['error'] != null) return j['error'].toString();
    // TomTom's own errors: {"detailedError": {"message": "..."}} or {"errorText": "..."}
    if (j is Map && j['detailedError'] is Map) return (j['detailedError'] as Map)['message']?.toString() ?? '';
    if (j is Map && j['errorText'] != null) return j['errorText'].toString();
  } catch (_) {}
  return '';
}

/// Network helpers + online/offline state + TomTom availability.
class Net {
  static bool online = true;
  static final onlineChanges = ValueNotifier<bool>(true);

  static Future<void> init() async {
    try {
      final r = await Connectivity().checkConnectivity();
      _set(!r.contains(ConnectivityResult.none));
    } catch (_) {}
    Connectivity().onConnectivityChanged.listen((r) => _set(!r.contains(ConnectivityResult.none)));
  }

  static void _set(bool v) {
    online = v;
    onlineChanges.value = v;
  }

  static Future<http.Response> get(String url, {int ms = 20000, Map<String, String>? headers}) async {
    final r = await http.get(Uri.parse(url), headers: headers).timeout(Duration(milliseconds: ms));
    if (r.statusCode < 200 || r.statusCode >= 300) throw HttpErr(r.statusCode, _why(r));
    return r;
  }

  static Future<dynamic> getJson(String url, {int ms = 20000, Map<String, String>? headers}) async {
    final r = await get(url, ms: ms, headers: headers);
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  static Future<dynamic> postForm(String url, String body, {int ms = 25000}) async {
    final r = await http
        .post(Uri.parse(url), headers: {'Content-Type': 'application/x-www-form-urlencoded'}, body: body)
        .timeout(Duration(milliseconds: ms));
    if (r.statusCode < 200 || r.statusCode >= 300) throw HttpErr(r.statusCode);
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  // ---------- TomTom (optional; falls back to free services automatically) ----------
  static int ttDown = 0;
  static void Function(String msg)? onToast;

  /// A TomTom key inside the app (optional, not recommended). Normally empty: TomTom is reached
  /// through the backend's /tt/ proxy, which adds the key on the server.
  static String ttKey() => (Store.ls('ttkey')?.toString() ?? Cfg.tomtomKey).trim();
  static bool get ttProxy => Cfg.ttProxy && Backend.on;
  static bool ttAvail() => ttKey().isNotEmpty || ttProxy;
  static String prov() => Store.ls('prov')?.toString() ?? 'osm';
  static bool ttOn() =>
      ttAvail() && online && !(ttDown > 0 && DateTime.now().millisecondsSinceEpoch - ttDown < 15 * 60000);
  static bool ttTiles() => ttOn() && prov() == 'tomtom';

  /// Where TomTom requests go: the backend proxy, or TomTom directly when a key is built into the app.
  static String ttBase() => ttKey().isNotEmpty
      ? 'https://api.tomtom.com/'
      : '${Backend.burl().replaceAll(RegExp(r'/+$'), '')}/tt/';
  static String ttQ() => ttKey().isNotEmpty ? 'key=${Uri.encodeComponent(ttKey())}' : 'p=1';

  static void ttSet(String why) {
    if (ttDown == 0) onToast?.call('TomTom is not answering ($why) — switched to OpenStreetMap for now');
    ttDown = DateTime.now().millisecondsSinceEpoch;
    ttChanged.value++;
  }

  static final ttChanged = ValueNotifier<int>(0);

  /// Why TomTom was switched off last time (shown in ⋯ → Maps: TomTom and in the toast).
  static String ttWhy = '';

  static void ttFail(Object e) {
    if (e is HttpErr && (e.code == 401 || e.code == 403 || e.code == 404 || e.code == 429)) {
      final w = e.why.toLowerCase();
      // the real reason, from our backend or from TomTom, instead of a guess
      ttWhy = w.contains('not set up')
          ? 'no TomTom key on the server — add the TOMTOM_KEY secret and run “Deploy backend”'
          : w.contains('too many')
              ? 'too many requests from this phone, try again in a minute'
              : w.contains('not allowed')
                  ? 'this TomTom service is blocked by the server'
                  : e.code == 429
                      ? 'TomTom daily limit reached'
                      : e.code == 403 || e.code == 401
                          ? 'TomTom refused the key${e.why.isNotEmpty ? ': ${e.why}' : ''}'
                          : 'HTTP ${e.code}${e.why.isNotEmpty ? ': ${e.why}' : ''}';
      ttSet(ttWhy);
    }
  }
}
