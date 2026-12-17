import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';
import 'net.dart';

/// A Google search suggestion (its position isn't known until it is opened).
class GSug {
  final String id, n, sub;
  const GSug(this.id, this.n, this.sub);
}

/// The Google map as a map picture, for admins only (Layers → Map source → Google).
///
/// The pictures come through our backend (/gm/…), which adds the Google key and checks on every request that the
/// person is an admin. Before the map switches, the backend is asked once whether Google works; on any problem
/// the app stays on (or goes back to) the normal map and says why.
class GMap {
  /// Signed in as an admin: the choice is offered.
  static bool get allowed => Backend.on && Auth.signedIn && Auth.sess?.admin == true;

  /// The admin chose Google.
  static bool get wanted => allowed && Net.prov() == 'google';

  /// Google's pictures are on the map now.
  static bool get on => wanted && Net.online && _okFor.isNotEmpty && _okFor == Auth.sess?.email;

  static String _okFor = ''; // the admin the backend said yes to
  static bool _busy = false;
  static bool get busy => _busy;
  static int _retryAt = 0;

  /// Why it is not working ('' = no problem known).
  static String why = '';

  static String get _base => '${Backend.burl().replaceAll(RegExp(r'/+$'), '')}/gm/';

  /// Switches the Google map on when it is chosen. [force]: the admin just tapped it (try again now, and say why not).
  static Future<void> start({bool force = false}) async {
    if (!wanted || on || _busy || !Net.online) return;
    if (!force && nowMs() < _retryAt) return;
    _busy = true;
    final mail = Auth.sess?.email ?? '';
    try {
      await Net.refreshPass();
      try {
        await _ask('check', {});
      } on HttpErr catch (e) {
        if (e.code != 401 && e.code != 403) rethrow;
        // the pass is from before signing in (or ran out): once more with a new one
        if (force) {
          await Auth.withTok();
        } else if (!Auth.tokValid()) {
          await Auth.refreshSilently();
        }
        await Net.refreshPass(force: true);
        await _ask('check', {});
      }
      _okFor = mail;
      why = '';
      _pass = '';
      Net.ttChanged.value++; // draw the map again
    } catch (e) {
      _fail(e, tell: force);
    } finally {
      _busy = false;
    }
  }

  static void _fail(Object e, {bool tell = true}) {
    final was = on;
    final net = e is! HttpErr; // no answer at all: try again soon; a refusal: only when asked, or after an hour
    _retryAt = nowMs() + (net ? 60000 : 3600000);
    _okFor = '';
    why = e is HttpErr
        ? (e.code == 404 && e.why.isEmpty
            ? 'The server is older than this app. Run “Deploy backend (Neon)” on GitHub.'
            : e.why.isNotEmpty
                ? e.why
                : 'The server answered ${e.code}.')
        : errMsg(e, 'The server could not be reached.');
    if (tell || was) Net.onToast?.call('Google map is off: $why');
    Net.ttChanged.value++;
  }

  static Future<Map<String, dynamic>> _ask(String what, Map<String, String> q) async {
    final p = {...q, 'p': Net.pass}.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&');
    return asMap(await Net.getJson('$_base$what?$p', ms: 15000));
  }

  // ---- search, places, routes (shown only, never stored: see ui/google_ui.dart) ----
  /// Asks the backend for Google data; throws a message to show. A problem here doesn't switch the map off.
  static Future<Map<String, dynamic>> data(String what, Map<String, String> q) async {
    if (!on) throw 'The Google map is off.';
    try {
      await Net.refreshPass();
      return await _ask(what, q);
    } on HttpErr catch (e) {
      if (e.code == 401) Net.refreshPass(force: true);
      throw e.code == 404 && e.why.isEmpty
          ? 'The server is older than this app. Run “Deploy backend (Neon)” on GitHub.'
          : (e.why.isNotEmpty ? e.why : 'The server answered ${e.code}.');
    }
  }

  static Future<List<GSug>> suggest(String q, String session, {double? lat, double? lng}) async {
    final j = await data('suggest', {
      'q': q,
      's': session,
      if (lat != null && lng != null) 'at': '${lat.toStringAsFixed(3)},${lng.toStringAsFixed(3)}',
    });
    return asList(j['list']).map(asMap).map((x) => GSug(toS(x['id']), toS(x['n']), toS(x['sub']))).where((x) => x.id.isNotEmpty).toList();
  }

  static String photoUrl(String name, int w) =>
      '${_base}photo?n=${Uri.encodeQueryComponent(name)}&w=$w&p=${Uri.encodeQueryComponent(pass)}';

  // ---- pictures ----
  // the pass is part of every picture's address, so the map keeps one for 8 hours (a pass lasts 12)
  static String _pass = '';
  static int _passT = 0;
  static String get pass {
    if (Net.pass.isNotEmpty && (_pass.isEmpty || nowMs() - _passT > 8 * 3600000)) {
      _pass = Net.pass;
      _passT = nowMs();
    }
    return _pass;
  }

  /// map / dark / terrain / sat / hyb, from the app's own map settings.
  static String kind(String lyr, {required bool dark, required bool hills}) =>
      lyr == 'sat' || lyr == 'hyb' ? lyr : (dark ? 'dark' : (hills ? 'terrain' : 'map'));

  static String tiles(String kind, bool traffic) =>
      '${_base}tile/$kind/{z}/{x}/{y}?${traffic ? 't=1&' : ''}p=${Uri.encodeQueryComponent(pass)}';

  // ---- copyright line (Google requires it for exactly what is on screen) ----
  static final copyright = ValueNotifier<String>('');
  static Timer? _deb;
  static int _seq = 0;

  static void view(String kind, bool traffic, double n, double s, double e, double w, double zoom) {
    if (!on) return;
    _deb?.cancel();
    _deb = Timer(const Duration(milliseconds: 700), () async {
      final seq = ++_seq;
      try {
        final j = await _ask('view', {
          'kind': kind,
          if (traffic) 't': '1',
          'north': n.toStringAsFixed(5),
          'south': s.toStringAsFixed(5),
          'east': e.toStringAsFixed(5),
          'west': w.toStringAsFixed(5),
          'zoom': zoom.toStringAsFixed(1),
        });
        if (seq == _seq) copyright.value = toS(j['copyright']);
      } on HttpErr catch (x) {
        if (x.code == 401) {
          Net.refreshPass(force: true);
        } else if (on && x.code != 400) {
          _fail(x); // limit reached, no longer an admin, key switched off…: back to the normal map
        }
      } catch (_) {} // no answer this time: the last line stays
    });
  }
}
