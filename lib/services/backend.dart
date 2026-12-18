import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/config.dart';
import '../core/store.dart';
import '../core/util.dart';
import 'net.dart';

/// Your backend (Neon Function in neon/functions/api.ts; formerly Google Apps Script): place database, community places,
/// suggestions, admin review, entry fees, best times and support messages.
class Backend {
  // A different backend from settings only in debug builds; release builds always use the built-in BACKEND_URL.
  static String burl() => ((kDebugMode ? Store.ls('gburl')?.toString() : null) ?? Cfg.backendUrl).trim();
  static bool get on => burl().isNotEmpty;

  /// Returns the current Google access token (set by Auth).
  static String? Function()? token;

  /// Gets a fresh Google token after the server refused ours (set by Auth). True when there is a new one.
  static Future<bool> Function()? renew;

  // Photos / videos: ids starting with "n:" are in Neon Object Storage (served through a short-lived
  // signed link from the backend); older ids are Google Drive files from the Apps Script days.
  // Photos of approved places are public; others need the app pass (the owner's or an admin's).
  static String _neon(String id) => '${burl()}?action=media&k=${Uri.encodeComponent(id.substring(2))}'
      '${Net.pass.isNotEmpty ? '&a=${Uri.encodeQueryComponent(Net.pass)}' : ''}';
  static String dimg(String id, [int w = 1000]) =>
      id.startsWith('n:') ? _neon(id) : 'https://drive.google.com/thumbnail?id=${Uri.encodeComponent(id)}&sz=w$w';
  static String dvid(String id) =>
      id.startsWith('n:') ? _neon(id) : 'https://drive.google.com/file/d/${Uri.encodeComponent(id)}/preview';
  static String dview(String id) => id.startsWith('n:') ? _neon(id) : 'https://drive.google.com/file/d/$id/view';

  static Future<Map<String, dynamic>> getAction(String query, {int ms = 15000}) async {
    return asMap(await Net.getJson('${burl()}?$query', ms: ms));
  }

  /// GET with an ETag: sends the tag of the copy the app already has; [j] is null when the server answers
  /// "304 Not Modified" (keep using the saved copy). [tag] is the tag to keep with the answer.
  /// In the browser the browser's own cache does this, so no tag is sent from there.
  static Future<({Map<String, dynamic>? j, String tag})> getTagged(String query, String tag, {int ms = 15000}) async {
    if (!on) throw 'Community places are not set up yet (BACKEND_URL is empty).';
    final r = await http
        .get(Uri.parse('${burl()}?$query'), headers: kIsWeb || tag.isEmpty ? null : {'If-None-Match': tag})
        .timeout(Duration(milliseconds: ms));
    if (r.statusCode == 304) return (j: null, tag: tag);
    if (r.statusCode < 200 || r.statusCode >= 300) throw HttpErr(r.statusCode);
    return (j: asMap(jsonDecode(utf8.decode(r.bodyBytes))), tag: r.headers['etag'] ?? '');
  }

  /// POST an action as JSON (text/plain avoids a CORS pre-flight on the web). 20 s, or [secs] for uploads.
  /// When the server says the sign-in expired, a fresh token is fetched and the call is tried once more.
  static Future<Map<String, dynamic>> api(String action, [Map<String, dynamic>? data, int secs = 20]) async {
    try {
      return await _api(action, data, secs);
    } on ServerErr catch (e) {
      final sent = token?.call() != null;
      if (!sent || !e.message.contains('sign-in has expired') || renew == null) rethrow;
      if (!await renew!()) rethrow;
      return _api(action, data, secs);
    }
  }

  static Future<Map<String, dynamic>> _api(String action, Map<String, dynamic>? data, int secs) async {
    if (!on) throw 'Community places are not set up yet (BACKEND_URL is empty).';
    final body = jsonEncode({'action': action, 'token': token?.call(), ...?data});
    http.Response r;
    try {
      r = await http
          .post(Uri.parse(burl()), headers: {'Content-Type': 'text/plain;charset=utf-8'}, body: body)
          .timeout(Duration(seconds: secs));
    } on TimeoutException {
      throw const NetErr('The server took too long to answer. Please try again.');
    } catch (e) {
      throw const NetErr('Could not reach the server. Check your internet.');
    }
    Map<String, dynamic> j;
    try {
      j = asMap(jsonDecode(utf8.decode(r.bodyBytes)));
    } catch (_) {
      throw ServerErr('The server answered something unexpected (HTTP ${r.statusCode}).', r.statusCode);
    }
    if (j['ok'] != true) throw ServerErr(toS(j['error']).isNotEmpty ? toS(j['error']) : 'Request failed.', r.statusCode);
    return j;
  }

  /// Admin: adds one photo / video to the live place [pid] (straight to storage when possible, else through the
  /// function). Returns the place's media list after it.
  static Future<List<Map<String, dynamic>>> uploadPlaceMedia(String pid, String name, String type, Uint8List bytes) async {
    List<Map<String, dynamic>> list(Map<String, dynamic> j) => asList(j['media']).map(asMap).toList();
    try {
      final u = await api('placeMediaUrl', {'pid': pid, 'name': name, 'type': type, 'size': bytes.length});
      final put = await http
          .put(Uri.parse(toS(u['url'])), headers: {'Content-Type': type}, body: bytes)
          .timeout(const Duration(minutes: 5));
      if (put.statusCode >= 200 && put.statusCode < 300) return list(await api('placeMediaDone', {'pid': pid, 'key': u['key']}));
    } on ServerErr catch (e) {
      if (!e.message.contains('Unknown action')) rethrow;
    } catch (_) {}
    return list(await api('placeMediaUpload', {
      'pid': pid,
      'file': {'name': name, 'type': type, 'data': base64Encode(bytes)}
    }, 180));
  }

  /// Uploads one photo / video of request [id]: straight to storage with a presigned link when possible, else
  /// through the function as base64 (older servers, or storage that refuses the browser's PUT).
  static Future<void> upload(String id, String name, String type, Uint8List bytes) async {
    try {
      final u = await api('uploadUrl', {'id': id, 'name': name, 'type': type, 'size': bytes.length});
      final put = await http
          .put(Uri.parse(toS(u['url'])), headers: {'Content-Type': type}, body: bytes)
          .timeout(const Duration(minutes: 5));
      if (put.statusCode >= 200 && put.statusCode < 300) {
        await api('uploadDone', {'id': id, 'key': u['key']});
        return;
      }
    } on ServerErr catch (e) {
      // a real refusal (too large, too many files…) is final; "unknown action" from an older server is not
      if (!e.message.contains('Unknown action')) rethrow;
    } catch (_) {}
    await api('upload', {
      'id': id,
      'file': {'name': name, 'type': type, 'data': base64Encode(bytes)}
    }, 180);
  }
}
