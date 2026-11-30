import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/config.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'net.dart';

/// Your backend (Neon Function in neon/functions/api.ts; formerly Google Apps Script): place database, community places,
/// suggestions, admin review, entry fees, best times and support messages.
class Backend {
  static String burl() => (Store.ls('gburl')?.toString() ?? Cfg.backendUrl).trim();
  static bool get on => burl().isNotEmpty;

  /// Returns the current Google access token (set by Auth).
  static String? Function()? token;

  // Photos / videos: ids starting with "n:" are in Neon Object Storage (served through a short-lived
  // signed link from the backend); older ids are Google Drive files from the Apps Script days.
  static String _neon(String id) => '${burl()}?action=media&k=${Uri.encodeComponent(id.substring(2))}';
  static String dimg(String id, [int w = 1000]) =>
      id.startsWith('n:') ? _neon(id) : 'https://drive.google.com/thumbnail?id=${Uri.encodeComponent(id)}&sz=w$w';
  static String dvid(String id) =>
      id.startsWith('n:') ? _neon(id) : 'https://drive.google.com/file/d/${Uri.encodeComponent(id)}/preview';
  static String dview(String id) => id.startsWith('n:') ? _neon(id) : 'https://drive.google.com/file/d/$id/view';

  static Future<Map<String, dynamic>> getAction(String query, {int ms = 15000}) async {
    return asMap(await Net.getJson('${burl()}?$query', ms: ms));
  }

  /// POST an action. Apps Script reads the JSON body; text/plain avoids a CORS pre-flight on the web.
  static Future<Map<String, dynamic>> api(String action, [Map<String, dynamic>? data]) async {
    if (!on) throw 'Community places are not set up yet (BACKEND_URL is empty).';
    final body = jsonEncode({'action': action, 'token': token?.call(), ...?data});
    http.Response r;
    try {
      r = await http
          .post(Uri.parse(burl()), headers: {'Content-Type': 'text/plain;charset=utf-8'}, body: body)
          .timeout(const Duration(seconds: 90));
      // Apps Script answers with a redirect to googleusercontent.com on some platforms
      if (r.statusCode == 302 || r.statusCode == 303) {
        final loc = r.headers['location'];
        if (loc != null) r = await http.get(Uri.parse(loc)).timeout(const Duration(seconds: 60));
      }
    } catch (e) {
      throw 'Could not reach the server. Check your internet.';
    }
    Map<String, dynamic> j;
    try {
      j = asMap(jsonDecode(utf8.decode(r.bodyBytes)));
    } catch (_) {
      throw 'Could not reach the server. Check your internet.';
    }
    if (j['ok'] != true) throw toS(j['error']).isNotEmpty ? toS(j['error']) : 'Request failed.';
    return j;
  }
}
