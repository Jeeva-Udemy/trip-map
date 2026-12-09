import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';
import 'friends.dart';
import 'net.dart';

/// Votes on one place of the group trip.
class GVote {
  final int up, down, mine; // mine: 1 / -1 / 0
  const GVote(this.up, this.down, this.mine);
}

/// Someone in the group reached a stop.
class GReach {
  final String place, email, name;
  final int at;
  GReach(this.place, this.email, this.name, this.at);
  String get short => (name.isNotEmpty ? name : email.split('@').first).split(' ').first;
}

/// Group trips: a friends' group (👥) shares one trip. Everyone sees the same plan, votes 👍 / 👎 on places,
/// and sees who reached which stop. Refreshed with the friends' 15-second update while it is on screen.
class GroupTrip extends ChangeNotifier {
  static final i = GroupTrip._();
  GroupTrip._() {
    Friends.i.pullHooks.add(_onPull);
  }

  String code = '';
  Trip? trip;
  String by = '';
  int t = 0;
  Map<String, GVote> votes = {};
  List<GReach> reached = [];
  bool loading = false;
  int _watch = 0;

  /// A screen shows the group trip: keep it fresh.
  void watch(bool on) {
    _watch = math.max(0, _watch + (on ? 1 : -1));
    if (on) pull();
  }

  void _onPull() {
    if (_watch > 0) pull();
  }

  Future<void> pull() async {
    final c = Friends.i.cur;
    if (c.isEmpty || !Auth.signedIn || !Net.online) {
      if (c != code) {
        code = c;
        trip = null;
        votes = {};
        reached = [];
        notifyListeners();
      }
      return;
    }
    if (code != c) {
      code = c;
      trip = null;
      votes = {};
      reached = [];
      loading = true;
      notifyListeners();
    }
    try {
      final j = await Backend.api('gtGet', {'code': c});
      if (Friends.i.cur != c) return;
      trip = j['trip'] is Map ? Trip.fromJson(j['trip']) : null;
      by = toS(j['by']);
      t = toI(j['t']);
      votes = {
        for (final v in asList(j['votes']))
          toS(asMap(v)['place']): GVote(toI(asMap(v)['up']), toI(asMap(v)['down']), toI(asMap(v)['mine']))
      };
      reached = asList(j['reached'])
          .map(asMap)
          .map((r) => GReach(toS(r['place']), toS(r['email']), toS(r['name']), toI(r['at'])))
          .toList();
    } catch (_) {
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// Share [tr] with the group ([fresh]: a new trip — clears the old votes and arrivals).
  Future<void> share(Trip tr, {bool fresh = true}) async {
    final c = Friends.i.cur;
    if (c.isEmpty) throw 'Choose a group first.';
    await Auth.withTok();
    final j = tr.toJson(slim: true)
      ..remove('uid')
      ..remove('track')
      ..remove('photos')
      ..remove('viewed');
    await Backend.api('gtSet', {'code': c, 'trip': j, 'fresh': fresh});
    await pull();
  }

  Future<void> stopSharing() async {
    final c = Friends.i.cur;
    if (c.isEmpty) return;
    await Auth.withTok();
    await Backend.api('gtClear', {'code': c});
    await pull();
  }

  /// 👍 = 1, 👎 = -1, 0 = take my vote back.
  Future<void> vote(String place, int v) async {
    final c = Friends.i.cur;
    if (c.isEmpty) return;
    final old = votes[place] ?? const GVote(0, 0, 0);
    // show it at once, then ask the server
    votes[place] = GVote(old.up - (old.mine > 0 ? 1 : 0) + (v > 0 ? 1 : 0), old.down - (old.mine < 0 ? 1 : 0) + (v < 0 ? 1 : 0), v);
    notifyListeners();
    try {
      await Auth.withTok();
      await Backend.api('gtVote', {'code': c, 'place': place, 'vote': v});
    } catch (_) {
      votes[place] = old;
      notifyListeners();
    }
  }

  /// You reached [placeKey]: tell the group (only when it is a stop of the group's trip).
  Future<void> reachedPlace(String placeKey) async {
    final c = Friends.i.cur;
    if (c.isEmpty || !Auth.signedIn || !Net.online) return;
    if (trip == null || code != c) await pull();
    final tr = trip;
    if (tr == null || !tr.places.any((p) => p.key == placeKey)) return;
    try {
      await Auth.withTok();
      await Backend.api('gtReach', {'code': c, 'place': placeKey});
      await pull();
    } catch (_) {}
  }

  /// Called by navigation when you reach a place (does nothing when you are in no group).
  void arrivedAt(String placeKey) {
    reachedPlace(placeKey);
  }

  /// The places the group wants: more 👍 than 👎 (places nobody voted on stay in).
  Map<String, int>? selFromVotes() {
    final tr = trip;
    if (tr == null) return null;
    final keep = {
      for (final p in tr.places)
        if ((votes[p.key]?.up ?? 0) >= (votes[p.key]?.down ?? 0)) p.key: 1
    };
    return keep.isEmpty || keep.length == tr.places.length ? null : keep;
  }

  List<GReach> reachedAt(String placeKey) => reached.where((r) => r.place == placeKey).toList();
}

/// One expense in the group ("who paid what during the trip").
class Expense {
  final String id, email, name, note;
  final double amount;
  final int t;
  Expense(this.id, this.email, this.name, this.amount, this.note, this.t);
  String get short => (name.isNotEmpty ? name : email.split('@').first).split(' ').first;
}

class Expenses {
  /// The group's expenses and members.
  static Future<(List<Expense>, List<(String, String)>)> list(String code) async {
    await Auth.withTok();
    final j = await Backend.api('exList', {'code': code});
    final ex = asList(j['expenses'])
        .map(asMap)
        .map((e) => Expense(toS(e['id']), toS(e['email']), toS(e['name']), toD(e['amount']), toS(e['note']), toI(e['t'])))
        .toList();
    final mem = asList(j['members']).map(asMap).map((m) => (toS(m['email']), toS(m['name']))).toList();
    return (ex, mem);
  }

  static Future<void> add(String code, double amount, String note) async {
    await Auth.withTok();
    await Backend.api('exAdd', {'code': code, 'amount': amount, 'note': note});
  }

  static Future<void> remove(String code, String id) async {
    await Auth.withTok();
    await Backend.api('exDel', {'code': code, 'id': id});
  }

  /// Split equally among the members: what each paid minus their share (+ = gets money back).
  static Map<String, double> balances(List<Expense> ex, List<(String, String)> members) {
    final b = {for (final m in members) m.$1: 0.0};
    for (final e in ex) {
      b[e.email] = (b[e.email] ?? 0) + e.amount;
    }
    final total = ex.fold<double>(0, (s, e) => s + e.amount);
    final share = b.isEmpty ? 0.0 : total / b.length;
    return b.map((k, v) => MapEntry(k, v - share));
  }

  /// Fewest payments that settle everyone: (from, to, amount).
  static List<(String, String, double)> settle(Map<String, double> bal) {
    final owe = bal.entries.where((e) => e.value < -.5).map((e) => [e.key, -e.value]).toList()
      ..sort((a, b) => (b[1] as double).compareTo(a[1] as double));
    final get = bal.entries.where((e) => e.value > .5).map((e) => [e.key, e.value]).toList()
      ..sort((a, b) => (b[1] as double).compareTo(a[1] as double));
    final out = <(String, String, double)>[];
    var i = 0, j = 0;
    while (i < owe.length && j < get.length) {
      final x = math.min(owe[i][1] as double, get[j][1] as double);
      out.add((owe[i][0] as String, get[j][0] as String, x));
      owe[i][1] = (owe[i][1] as double) - x;
      get[j][1] = (get[j][1] as double) - x;
      if ((owe[i][1] as double) < .5) i++;
      if ((get[j][1] as double) < .5) j++;
    }
    return out;
  }
}
