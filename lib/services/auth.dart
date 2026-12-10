import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;

import '../core/config.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'backend.dart';
import 'net.dart';

/// Signed-in user (or guest). Same fields the web app keeps in localStorage "sess".
class Sess {
  String uid, email, name, pic;
  String? tok;
  int exp;
  bool drive, admin, guest;
  Sess({
    this.uid = 'guest',
    this.email = '',
    this.name = '',
    this.pic = '',
    this.tok,
    this.exp = 0,
    this.drive = false,
    this.admin = false,
    this.guest = true,
  });
  Map<String, dynamic> toJson() => {
        'uid': uid,
        'email': email,
        'name': name,
        'pic': pic,
        'tok': tok,
        'exp': exp,
        'drive': drive,
        'admin': admin,
        'guest': guest,
      };
  static Sess? fromJson(dynamic v) {
    if (v is! Map) return null;
    final j = asMap(v);
    return Sess(
        uid: toS(j['uid']),
        email: toS(j['email']),
        name: toS(j['name']),
        pic: toS(j['pic']),
        tok: j['tok'] == null ? null : toS(j['tok']),
        exp: toI(j['exp']),
        drive: j['drive'] == true,
        admin: j['admin'] == true,
        guest: j['guest'] == true);
  }
}

class Auth {
  static const driveScope = 'https://www.googleapis.com/auth/drive.appdata';
  static const scopes = ['openid', 'email', 'profile', driveScope];

  static Sess? sess = Sess.fromJson(Store.ls('sess'));
  static bool get signedIn => sess != null && !sess!.guest;

  static GoogleSignIn? _gs;
  static GoogleSignIn get gs {
    String? cid;
    if (kIsWeb) {
      cid = Cfg.googleWebClientId.isEmpty ? null : Cfg.googleWebClientId;
    } else if (defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.macOS) {
      cid = Cfg.googleIosClientId.isEmpty ? null : Cfg.googleIosClientId;
    }
    return _gs ??= GoogleSignIn(clientId: cid, scopes: scopes);
  }

  /// Google sign-in is possible on this build.
  static bool canGoogle() {
    if (kIsWeb) return Cfg.googleWebClientId.isNotEmpty;
    if (defaultTargetPlatform == TargetPlatform.iOS) return Cfg.googleIosClientId.isNotEmpty;
    return true; // Android uses the app's package name + signing key registered in Google Cloud
  }

  static void save() => Store.lsSet('sess', sess?.toJson());

  static bool tokValid() =>
      sess != null && !sess!.guest && sess!.tok != null && DateTime.now().millisecondsSinceEpoch < sess!.exp - 60000;

  static String? token() => sess?.tok;

  static void init() {
    Backend.token = token;
    Backend.renew = renew;
  }

  /// The server said our Google token is no longer valid (Android can hand back an older cached token, so our own
  /// "about an hour" guess was wrong). Drop it and get a really fresh one without a pop-up when possible.
  static Future<bool> renew() async {
    if (sess == null || sess!.guest) return false;
    sess!.tok = null;
    sess!.exp = 0;
    save();
    // never let a stuck Google service hold up the request that asked for the new token
    return refreshSilently().timeout(const Duration(seconds: 15), onTimeout: () => false);
  }

  static Future<void> _fromAccount(GoogleSignInAccount acc) async {
    final a = await acc.authentication;
    final tok = a.accessToken;
    if (tok == null) throw 'Google did not give an access token.';
    var drive = true;
    if (kIsWeb) {
      try {
        drive = await gs.canAccessScopes([driveScope], accessToken: tok);
      } catch (_) {}
    }
    sess = Sess(
        uid: acc.email,
        email: acc.email,
        name: acc.displayName ?? acc.email,
        pic: acc.photoUrl ?? '',
        tok: tok,
        exp: DateTime.now().millisecondsSinceEpoch + 3500 * 1000,
        drive: drive,
        admin: sess?.admin ?? false,
        guest: false);
    save();
    Store.lsSet('lastUser', {'email': sess!.email, 'name': sess!.name, 'pic': sess!.pic});
    if (!_hadPass) {
      _hadPass = true;
      Net.refreshPass(force: true); // a pass tied to this account (own photos; admins: all)
    }
  }

  static bool _hadPass = false;

  /// Interactive sign-in. Throws a friendly message.
  static Future<void> signIn({bool another = false}) async {
    if (!canGoogle()) throw 'Google sign-in is not set up for this app yet. You can continue without signing in.';
    if (!Net.online) throw 'You are offline. Connect to sign in, or continue without signing in.';
    try {
      if (another) {
        try {
          await gs.signOut();
        } catch (_) {}
      }
      final acc = await gs.signIn();
      if (acc == null) throw 'The Google window was closed before signing in finished.';
      await _fromAccount(acc);
    } catch (e) {
      if (e is String || e is AppErr) rethrow;
      final s = e.toString();
      if (RegExp('popup_closed|canceled|cancelled|sign_in_canceled').hasMatch(s)) {
        throw 'The Google window was closed before signing in finished.';
      }
      if (RegExp('popup_failed|popup_blocked').hasMatch(s)) {
        throw 'The browser blocked the Google sign-in pop-up. Allow pop-ups for this page and try again.';
      }
      if (RegExp('ApiException: 10|DEVELOPER_ERROR').hasMatch(s)) {
        throw 'Google sign-in is not set up for this Android build yet (SHA-1 / package name not registered).';
      }
      throw 'Google sign-in failed. ($s)';
    }
  }

  /// A fresh token without a pop-up when possible (Android / iOS); on the web a tap may be needed.
  static Future<bool> refreshSilently() async {
    if (sess == null || sess!.guest || !Net.online) return false;
    try {
      final acc = gs.currentUser ?? await gs.signInSilently();
      if (acc == null) return false;
      if (!kIsWeb) {
        try {
          await acc.clearAuthCache();
        } catch (_) {}
      }
      await _fromAccount(acc);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Make sure there is a valid token (call from a button tap).
  static Future<void> withTok() async {
    if (tokValid()) return;
    if (!Net.online) throw 'You are offline.';
    if (await refreshSilently() && tokValid()) return;
    final acc = await gs.signIn();
    if (acc == null) throw 'Please sign in with Google.';
    if (!kIsWeb) {
      try {
        await acc.clearAuthCache(); // never reuse a cached (maybe old) token
      } catch (_) {}
    }
    await _fromAccount(acc);
  }

  static Future<void> signOut() async {
    try {
      await gs.signOut();
    } catch (_) {}
    sess = null;
    save();
    _hadPass = false;
    Net.refreshPass(force: true); // back to an anonymous pass
  }

  static void guest() {
    sess = Sess();
    save();
  }

  static Future<void> whoami() async {
    if (!signedIn || !Backend.on || !tokValid()) return;
    try {
      final j = await Backend.api('whoami');
      sess!.admin = j['admin'] == true;
      save();
    } catch (_) {}
  }

  // ---- Google Drive (hidden app folder) ----
  static Future<http.Response> gf(String url, {String method = 'GET', Map<String, String>? headers, String? body}) async {
    final h = {'Authorization': 'Bearer ${sess?.tok}', ...?headers};
    final req = http.Request(method, Uri.parse(url))..headers.addAll(h);
    if (body != null) req.bodyBytes = utf8.encode(body);
    final r = await http.Response.fromStream(await req.send()).timeout(const Duration(seconds: 40));
    if (r.statusCode == 401) {
      sess?.tok = null;
      save();
      throw 'auth';
    }
    if (r.statusCode == 403) throw 'noscope';
    if (r.statusCode == 404) throw 'gone';
    if (r.statusCode == 412) throw 'conflict'; // If-Match: the file changed since we read it
    if (r.statusCode < 200 || r.statusCode >= 300) throw 'http';
    return r;
  }
}
