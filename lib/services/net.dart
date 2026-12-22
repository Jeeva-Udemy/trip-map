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

  /// On Wi-Fi (or a wired connection) now: big downloads only then.
  static Future<bool> onWifi() async {
    try {
      final r = await Connectivity().checkConnectivity();
      return r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return false;
    }
  }

  static void _set(bool v) {
    online = v;
    onlineChanges.value = v;
  }

  // ---------- request groups: requests that can be stopped together ----------
  // Search-as-you-type asks several services per key press. When the next key is pressed, the answers to the
  // old words are no longer wanted: closing their group's connection stops those downloads at once.
  static const _gk = #netGroup;
  static final _groups = <String, http.Client>{};

  /// Runs [f]; every request it makes (also in the futures it starts) belongs to group [g].
  static R inGroup<R>(String g, R Function() f) => runZoned(f, zoneValues: {_gk: g});

  /// Stops every request still running in group [g] (they fail with a ClientException).
  static void cancelGroup(String g) => _groups.remove(g)?.close();

  static http.Client? _client() {
    final g = Zone.current[_gk];
    return g is String ? (_groups[g] ??= http.Client()) : null;
  }

  static Future<http.Response> get(String url, {int ms = 20000, Map<String, String>? headers}) async {
    // a TomTom proxy request built with an old (or no) pass: get a fresh one and use it
    if (ttKey().isEmpty && url.startsWith(ttBase()) && !passValid) {
      await refreshPass();
      url = url.replaceFirstMapped(RegExp(r'([?&])p=[^&]*'), (m) => '${m[1]}${ttQ()}');
    }
    final cl = _client();
    final r = await (cl != null ? cl.get(Uri.parse(url), headers: headers) : http.get(Uri.parse(url), headers: headers))
        .timeout(Duration(milliseconds: ms));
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
    if (r.statusCode < 200 || r.statusCode >= 300) throw HttpErr(r.statusCode, _why(r));
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  // ---------- TomTom (optional; falls back to free services automatically) ----------
  static int ttDown = 0;
  static void Function(String msg)? onToast;

  /// A TomTom key inside the app (optional, not recommended). Normally empty: TomTom is reached
  /// through the backend's /tt/ proxy, which adds the key on the server.
  // a key typed into settings is used only in debug builds
  static String ttKey() => ((kDebugMode ? Store.ls('ttkey')?.toString() : null) ?? Cfg.tomtomKey).trim();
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
  static String ttQ() => ttKey().isNotEmpty ? 'key=${Uri.encodeComponent(ttKey())}' : 'p=${Uri.encodeQueryComponent(_pass)}';

  // ---------- app pass ----------
  // A short-lived pass signed by the backend (12 h). The TomTom proxy refuses requests without one, and private
  // photos (your own suggestions / screenshots; everything for admins) are shown with it. Signed-in users get one
  // tied to their account, others an anonymous one. Renewed every 2 hours and whenever sign-in changes.
  static String _pass = '';
  static int _passExp = 0;
  static Future<void>? _passing;
  static Timer? _passTimer;
  static String get pass => passValid ? _pass : '';
  static bool get passValid => _pass.isNotEmpty && DateTime.now().millisecondsSinceEpoch < _passExp - 10 * 60000;

  static Future<void> refreshPass({bool force = false}) {
    if (!force && passValid) return Future.value();
    return _passing ??= _getPass().whenComplete(() => _passing = null);
  }

  static Future<void> _getPass() async {
    if (!Backend.on || !online) return;
    _passTimer ??= Timer.periodic(const Duration(hours: 2), (_) => refreshPass(force: true));
    final first = _pass.isEmpty;
    try {
      final tok = Backend.token?.call();
      Map<String, dynamic>? j;
      if (tok != null && tok.isNotEmpty) {
        try {
          j = await Backend.api('pass');
        } catch (_) {} // sign-in expired: an anonymous pass still works for maps
      }
      j ??= await Backend.getAction('action=appPass');
      final p = (j['pass'] ?? '').toString();
      if (p.isEmpty) return;
      _pass = p;
      _passExp = int.tryParse('${j['exp']}') ?? 0;
      if (first) ttChanged.value++; // map tiles were built without a pass: build them again
    } catch (_) {}
  }

  static void ttSet(String why) {
    if (ttDown == 0) onToast?.call('TomTom is not answering ($why) — switched to OpenStreetMap for now');
    ttDown = DateTime.now().millisecondsSinceEpoch;
    ttChanged.value++;
  }

  static final ttChanged = ValueNotifier<int>(0);

  /// Why TomTom was switched off last time (shown in ⋯ → Maps: TomTom and in the toast).
  static String ttWhy = '';

  static void ttFail(Object e) {
    if (e is HttpErr && e.code == 401 && e.why.toLowerCase().contains('pass')) {
      refreshPass(force: true); // the pass ran out: get a new one; TomTom itself is fine
      return;
    }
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
