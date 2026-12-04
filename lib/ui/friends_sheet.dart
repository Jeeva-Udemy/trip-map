import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/util.dart';
import '../services/auth.dart';
import '../services/friends.dart';
import '../services/net.dart';
import '../state/app_state.dart';
import 'common.dart';

/// 👥 on the map: friends' locations (groups of up to 10, joined with a group ID).
void openFriends(BuildContext context) {
  final f = Friends.i;
  if (!Auth.signedIn) {
    app.loginShown = true;
    app.notify();
    app.toast('Sign in with Google to see your friends on the map and share your location with them.', ms: 6000);
    return;
  }
  if (!f.show) f.setShow(true);
  f.loadGroups().catchError((_) {});
  showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => const FractionallySizedBox(heightFactor: .8, child: FriendsSheet())).whenComplete(() {
    // page closed: the 👥 button goes back to normal — unless you asked for the road to a friend (then it stays
    // on the map, and the button stays lit until you open the page and close it again)
    if (f.routeTo == null) f.setShow(false);
  });
}

/// Where you are now (GPS while tracking, else the last known fix).
LL? myLL() {
  final t = app.trk.pos;
  if (t != null) return LL(t.a, t.o);
  final g = app.gpsPos;
  if (g != null) return LL(g.lat, g.lng);
  final f = Friends.i;
  if (f.myLat != null) return LL(f.myLat!, f.myLng!);
  return null;
}

String ago(int ms) {
  final s = (nowMs() - ms) ~/ 1000;
  if (s < 60) return 'just now';
  if (s < 3600) return '${s ~/ 60} min ago';
  return '${s ~/ 3600} h ago';
}

class FriendsSheet extends StatefulWidget {
  const FriendsSheet({super.key});
  @override
  State<FriendsSheet> createState() => _FriendsSheetState();
}

class _FriendsSheetState extends State<FriendsSheet> {
  final nameCtrl = TextEditingController(), codeCtrl = TextEditingController();
  bool working = false;

  @override
  void dispose() {
    nameCtrl.dispose();
    codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() job) async {
    if (!Net.online) {
      app.toast('Friends need internet.');
      return;
    }
    setState(() => working = true);
    try {
      await job();
    } catch (e) {
      app.toast(e is String ? e : 'Something went wrong. Try again.');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  void _details(Friend m) {
    final me = myLL();
    if (me == null) {
      app.toast('Your location is not known yet — turn on 🧭 or share your location first.');
      return;
    }
    Friends.i.routeFor(m, me).then((_) {
      final r = Friends.i.route;
      app.cam(CamReq(fit: r != null && r.pts.length > 1 ? r.pts : [me, m.ll]));
    });
    Navigator.of(context).maybePop();
    app.toast('Showing the road to ${m.short}', ms: 3000);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Friends.i,
      builder: (context, _) {
        final f = Friends.i, g = f.group;
        return Padding(
          padding: EdgeInsets.fromLTRB(16, 14, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
          child: ListView(children: [
            Row(children: [
              const Text('👥 Friends', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              const Spacer(),
              if (working) spin(18),
              IconButton(tooltip: 'Close', onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close)),
            ]),
            mu('See where your friends are (up to 10 people per group). Only people who turn on "Share my location" '
                'appear, and only while their app is open.'),
            gap(10),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: f.sharing,
              title: const Text('Share my location', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: mu(f.sharing ? 'Your groups can see where you are' : 'Off — nobody can see you'),
              onChanged: (v) => f.setSharing(v, askLocation: () => app.ensureLocation()),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: f.show,
              title: const Text('Show friends on the map', style: TextStyle(fontWeight: FontWeight.w700)),
              onChanged: f.setShow,
            ),
            const Divider(),
            if (f.groups.isNotEmpty) ...[
              Wrap(spacing: 8, runSpacing: 6, children: [
                for (final x in f.groups)
                  ChoiceChip(label: Text('${x.name} (${x.n})'), selected: x.code == f.cur, onSelected: (_) => f.select(x.code)),
              ]),
              gap(8),
            ],
            if (g != null) ...[
              Row(children: [
                Expanded(
                    child: Text.rich(TextSpan(children: [
                  const TextSpan(text: 'Group ID  '),
                  TextSpan(text: g.code, style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 2, fontSize: 18)),
                ]))),
                TextButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: g.code));
                      app.toast('Group ID copied — send it to your friends so they can join');
                    },
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Copy')),
              ]),
              mu('${g.n} of ${Friends.maxMembers} people · updated ${f.lastPull > 0 ? ago(f.lastPull) : '…'}', size: 12),
              gap(6),
              if (f.members.isEmpty) mu('Loading…'),
              for (final m in f.members) _member(m),
              gap(6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                    onPressed: working ? null : () => _run(() => f.leave(g.code)),
                    child: Text('Leave this group', style: TextStyle(color: TG.coral))),
              ),
              const Divider(),
            ],
            const Text('Join a group', style: TextStyle(fontWeight: FontWeight.w700)),
            gap(6),
            Row(children: [
              Expanded(
                  child: TextField(
                      controller: codeCtrl,
                      textCapitalization: TextCapitalization.characters,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(hintText: 'Group ID (e.g. K7M2QX)', isDense: true))),
              gap(8),
              FilledButton(
                  onPressed: working || codeCtrl.text.trim().length < 4
                      ? null
                      : () => _run(() async {
                            await f.join(codeCtrl.text);
                            codeCtrl.clear();
                            app.toast('You joined the group');
                          }),
                  child: const Text('Join')),
            ]),
            gap(14),
            const Text('Make a new group', style: TextStyle(fontWeight: FontWeight.w700)),
            gap(6),
            Row(children: [
              Expanded(
                  child: TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(hintText: 'Group name (e.g. Yercaud trip)', isDense: true))),
              gap(8),
              FilledButton(
                  onPressed: working
                      ? null
                      : () => _run(() async {
                            final code = await f.create(nameCtrl.text);
                            nameCtrl.clear();
                            app.toast('Group made — its ID is $code. Share it with your friends.', ms: 8000);
                          }),
                  child: const Text('Create')),
            ]),
          ]),
        );
      },
    );
  }

  Widget _member(Friend m) {
    final f = Friends.i;
    final km = m.me ? null : f.kmTo(m);
    final status = m.me
        ? (f.sharing ? 'You · sharing' : 'You · not sharing')
        : m.active
            ? 'Sharing · ${ago(m.at)}'
            : m.hasPos
                ? 'Last seen ${ago(m.at)}'
                : 'Not sharing';
    final open = f.routeTo?.email == m.email;
    final r = open ? f.route : null;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(
          backgroundColor: m.active ? const Color(0xFF8E24AA) : TG.bd,
          child: Text(m.short.isNotEmpty ? m.short[0].toUpperCase() : '?', style: const TextStyle(color: Colors.white))),
      title: Text(m.name.isNotEmpty ? m.name : m.email, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        mu(status, size: 12),
        if (km != null) mu('${km < 1 ? '${(km * 1000).round()} m' : '${km.toStringAsFixed(1)} km'} away (straight line)', size: 12),
        if (r != null) mu('🚗 ${r.km.toStringAsFixed(1)} km by road · ${fmt(r.min)}', size: 12),
      ]),
      trailing: m.me || !m.hasPos ? null : TextButton(onPressed: () => _details(m), child: const Text('Route')),
    );
  }
}
