import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/util.dart';
import '../services/auth.dart';
import '../services/friends.dart';
import '../services/net.dart';
import '../state/app_state.dart';
import 'common.dart';
import 'nav_extras_ui.dart';
import 'social_ui.dart';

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
  showModalBottomSheet(useSafeArea: true,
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
      app.toast(errMsg(e, 'Something went wrong. Try again.'));
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  void _details(Friend m) {
    final me = myLL();
    if (me == null) {
      app.toast('Your location is not known yet — tap the location button on the map, or share your location first.');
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
              Icon(Icons.group_outlined, color: TG.mk),
              gap(10),
              const Text('Friends', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700)),
              const Spacer(),
              if (working) spin(18),
              IconButton(tooltip: 'Close', onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close)),
            ]),
            mu('See where your friends are (up to 10 people per group). Only people who turn on "Share my location" appear. '
                'No signal in the hills? Everyone stays on the map where they were last seen, and the road each phone '
                'recorded without signal is sent as soon as there is any network.'),
            gap(10),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: f.sharing,
              title: const Text('Share my location', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: mu(f.sharing
                  ? (f.waiting > 0
                      ? 'No signal — ${f.waiting} point${f.waiting == 1 ? '' : 's'} of your road will be sent when the network is back'
                      : 'Your groups can see where you are')
                  : 'Off — nobody can see you'),
              onChanged: (v) => f.setSharing(v, askLocation: () => app.ensureLocation()),
            ),
            if (f.sharing)
              SwitchListTile(
                contentPadding: const EdgeInsets.only(left: 16),
                value: f.bgOn,
                title: const Text('Keep sharing with the screen off'),
                subtitle: mu(
                    f.bgOn
                        ? 'Your road is recorded all the way, even without signal (a notification shows it)'
                        : 'Only while Tour Guide is open on the screen',
                    size: 12),
                onChanged: (v) => f.bgOn = v,
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: f.show,
              title: const Text('Show friends on the map', style: TextStyle(fontWeight: FontWeight.w700)),
              onChanged: f.setShow,
            ),
            // a link for anyone (family on WhatsApp), not just the group
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                  onPressed: () => openLiveShare(context),
                  icon: const Icon(Icons.share_location, size: 18),
                  label: const Text('🆘 Share live trip by WhatsApp (no app needed)')),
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
                  TextSpan(text: g.code, style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 2, fontSize: TS.xl)),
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
              const Divider(),
              const GroupExtras(), // group trip (votes, who reached which stop), meet-up point, expenses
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
        : m.active && !m.quiet
            ? 'Sharing · ${ago(m.at)}'
            : m.hasPos
                ? 'Last seen ${ago(m.at)}${m.quiet && m.mins < 12 * 60 ? ' · probably no signal' : ''}'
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
        if (r != null) mu('${r.km.toStringAsFixed(1)} km by road · ${fmt(r.min)}', size: 12),
      ]),
      trailing: m.me || !m.hasPos ? null : TextButton(onPressed: () => _details(m), child: const Text('Route')),
    );
  }
}

/// Small round pictures of the friends sharing their location now (on the trip card, in Trip Mode).
/// Tap one: how far they are, and the road to them drawn in purple.
class FriendAvatars extends StatefulWidget {
  const FriendAvatars({super.key});
  @override
  State<FriendAvatars> createState() => _FriendAvatarsState();
}

class _FriendAvatarsState extends State<FriendAvatars> {
  @override
  void initState() {
    super.initState();
    Friends.i.watch(true);
  }

  @override
  void dispose() {
    Friends.i.watch(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Friends.i,
      builder: (context, _) {
        final f = Friends.i;
        if (!f.watching) return const SizedBox.shrink();
        final l = f.activeOthers;
        if (l.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            Icon(Icons.group_outlined, size: 16, color: TG.mu),
              const SizedBox(width: 4),
            for (final m in l.take(8))
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Tooltip(
                  message: m.name.isNotEmpty ? m.name : m.email,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => friendDetails(context, m),
                    child: CircleAvatar(
                      radius: 14,
                      backgroundColor: f.routeTo?.email == m.email
                          ? const Color(0xFF6A1B9A)
                          : (m.quiet ? const Color(0xFF9E9E9E) : const Color(0xFF8E24AA)), // grey: no update lately
                      child: Text(m.short.isNotEmpty ? m.short[0].toUpperCase() : '?',
                          style: const TextStyle(color: Colors.white, fontSize: TS.m, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ),
              ),
            if (l.length > 8) mu('+${l.length - 8}', size: 12),
          ]),
        );
      },
    );
  }
}

/// A friend's details: last update, straight-line distance, and the road to them (drawn in purple on the map).
void friendDetails(BuildContext context, Friend m0) {
  final f = Friends.i;
  final me = myLL();
  if (me != null && f.routeTo?.email != m0.email) {
    f.routeFor(m0, me).then((_) {
      final r = f.route;
      if (f.routeTo?.email == m0.email) app.cam(CamReq(fit: r != null && r.pts.length > 1 ? r.pts : [me, m0.ll]));
    });
  }
  showModalBottomSheet(useSafeArea: true,
    context: context,
    backgroundColor: TG.card,
    builder: (_) => ListenableBuilder(
      listenable: f,
      builder: (context, _) {
        final m = f.members.firstWhere((x) => x.email == m0.email, orElse: () => m0);
        final km = f.kmTo(m);
        final on = f.routeTo?.email == m.email;
        final r = on ? f.route : null;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              CircleAvatar(
                  backgroundColor: const Color(0xFF8E24AA),
                  child: Text(m.short.isNotEmpty ? m.short[0].toUpperCase() : '?', style: const TextStyle(color: Colors.white))),
              gap(10),
              Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(m.name.isNotEmpty ? m.name : m.email,
                    style: const TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w800), maxLines: 1, overflow: TextOverflow.ellipsis),
                mu(m.active && !m.quiet ? 'Sharing · updated ${ago(m.at)}' : 'Last seen ${ago(m.at)}', size: 12),
              ])),
            ]),
            if (m.quiet) ...[
              gap(10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(12)),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(Icons.signal_cellular_connected_no_internet_0_bar, size: 20, color: TG.mu),
                  gap(8),
                  Expanded(
                      child: mu(
                          'No update for ${m.mins < 60 ? '${m.mins} min' : '${m.mins ~/ 60} h ${m.mins % 60} min'} — most likely no signal where they are. '
                          '${m.kmh > 0 ? 'They were moving at about ${m.kmh.round()} km/h${m.h != null ? ' heading ${compass(m.h!)}' : ''}, so they could be up to ~${m.reachKm!.toStringAsFixed(m.reachKm! < 10 ? 1 : 0)} km from there (the purple circle). ' : 'They were not moving then. '}'
                          'Their road is sent as soon as their phone gets network.',
                          size: 12.5)),
                ]),
              ),
            ],
            gap(12),
            if (me == null)
              mu('Your location is not known yet — tap the location button on the map to see how far they are.')
            else ...[
              if (km != null) Text('${km < 1 ? '${(km * 1000).round()} m' : '${km.toStringAsFixed(1)} km'} away in a straight line'),
              gap(4),
              if (on && r == null) mu('Finding the road…'),
              if (r != null)
                Text('${r.km.toStringAsFixed(1)} km by road · about ${fmt(r.min)}',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
              if (r != null) mu('The road to them is shown in purple on the map.', size: 12),
            ],
            gap(12),
            Row(children: [
              if (on)
                OutlinedButton(
                    onPressed: () {
                      f.clearRoute();
                      Navigator.of(context).maybePop();
                    },
                    child: const Text('Hide route'))
              else if (me != null)
                FilledButton(onPressed: () => f.routeFor(m, me), child: const Text('Show route')),
              const Spacer(),
              TextButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Close')),
            ]),
          ]),
        );
      },
    ),
  );
}
