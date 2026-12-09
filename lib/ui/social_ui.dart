import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../core/models.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/budget.dart';
import '../services/friends.dart';
import '../services/group_trip.dart';
import '../services/map_extras.dart';
import '../services/net.dart';
import '../services/place_files.dart';
import 'common.dart';

/// 🧳 Group trip, 📍 meet-up point and 💸 expenses — shown in the friends page for the chosen group.
class GroupExtras extends StatefulWidget {
  const GroupExtras({super.key});
  @override
  State<GroupExtras> createState() => _GroupExtrasState();
}

class _GroupExtrasState extends State<GroupExtras> {
  bool busy = false, showAll = false;

  @override
  void initState() {
    super.initState();
    GroupTrip.i.watch(true);
  }

  @override
  void dispose() {
    GroupTrip.i.watch(false);
    super.dispose();
  }

  Future<void> _run(Future<void> Function() f) async {
    if (!Net.online) {
      app.toast('This needs internet.');
      return;
    }
    setState(() => busy = true);
    try {
      await f();
    } catch (e) {
      app.toast(errMsg(e, 'Something went wrong. Try again.'));
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: GroupTrip.i,
        builder: (context, _) {
          final g = GroupTrip.i, a = app;
          final tr = g.trip;
          final me = Auth.sess?.email.toLowerCase() ?? '';
          final mine = a.dest; // the trip on your map (saved or not)
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.groups_outlined, color: TG.mk),
        gap(10),
        const Expanded(child: Text('Group trip', style: TextStyle(fontWeight: FontWeight.w700, fontSize: TS.xl))),
              if (busy || g.loading) spin(16),
            ]),
            if (tr == null) ...[
              mu('Share a trip with this group: everyone sees the same plan, votes on the places and sees who reached which stop.',
                  size: 12.5),
              gap(6),
              FilledButton.icon(
                  onPressed: mine == null || busy ? null : () => _run(() => g.share(mine)),
                  icon: const Icon(Icons.group_add_outlined, size: 18),
                  label: Text(mine == null ? 'Open a trip on the map first' : 'Share “${mine.titleText}”')),
            ] else ...[
              Text(tr.titleText, style: const TextStyle(fontWeight: FontWeight.w700)),
              mu('${tr.range.isNotEmpty ? '${tr.range} · ' : ''}${tr.chosen.length} places · shared by ${g.by == me ? 'you' : g.by.split('@').first}',
                  size: 12),
              gap(6),
              Wrap(spacing: 8, runSpacing: 6, children: [
                FilledButton(
                    onPressed: () {
                      final t = app.mkTrip(tr, dFrom: tr.dFrom.isNotEmpty ? tr.dFrom : null, dTo: tr.dTo.isNotEmpty ? tr.dTo : null, draft: true);
                      Navigator.of(context).maybePop();
                      app.openTrip(t);
                      app.toast('The group trip is on your map — tap Save on the trip bar to keep your own copy');
                    },
                    child: const Text('Open on my map')),
                OutlinedButton(
                    onPressed: () {
                      final sel = g.selFromVotes();
                      final t = app.mkTrip(tr, sel: sel, useSel: true, dFrom: tr.dFrom.isNotEmpty ? tr.dFrom : null, dTo: tr.dTo.isNotEmpty ? tr.dTo : null, draft: true);
                      Navigator.of(context).maybePop();
                      app.openTrip(t);
                      app.toast(sel == null ? 'All places kept (no place has more votes against than for)' : 'Planned with the ${sel.length} places the group voted for');
                    },
                    child: const Text('Plan with the votes')),
                if (mine != null && mine.id != tr.id)
                  OutlinedButton(onPressed: busy ? null : () => _run(() => g.share(mine)), child: const Text('Replace with my trip')),
                TextButton(
                    onPressed: busy ? null : () => _run(g.stopSharing),
                    child: Text('Stop sharing', style: TextStyle(color: TG.coral))),
              ]),
              gap(6),
              for (final p in (showAll ? tr.chosen : tr.chosen.take(8)))
                Builder(builder: (_) {
                  final v = g.votes[p.key] ?? const GVote(0, 0, 0);
                  final r = g.reachedAt(p.key);
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(children: [
                      Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(p.n, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                        if (r.isNotEmpty) mu('${r.map((x) => x.short).join(', ')} reached', size: 11.5),
                      ])),
                      _vote('👍', v.up, v.mine > 0, () => g.vote(p.key, v.mine > 0 ? 0 : 1)),
                      gap(4),
                      _vote('👎', v.down, v.mine < 0, () => g.vote(p.key, v.mine < 0 ? 0 : -1)),
                    ]),
                  );
                }),
              if (tr.chosen.length > 8)
                TextButton(
                    onPressed: () => setState(() => showAll = !showAll),
                    child: Text(showAll ? 'Show fewer' : 'Show all ${tr.chosen.length} places')),
            ],
            gap(8),
            Wrap(spacing: 8, runSpacing: 6, children: [
              OutlinedButton.icon(onPressed: () => _meetup(context), icon: const Icon(Icons.handshake_outlined, size: 18), label: const Text('Meet-up point')),
              OutlinedButton.icon(
                  onPressed: () => openExpenses(context), icon: const Icon(Icons.receipt_long_outlined, size: 18), label: const Text('Expenses')),
            ]),
          ]);
        },
      );

  Widget _vote(String e, int n, bool on, VoidCallback f) => Material(
        color: on ? TG.rt.withValues(alpha: .18) : TG.soft,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: f,
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), child: Text('$e $n')),
        ),
      );

  /// The middle of everyone sharing their location, moved to a real place close by (café, park, bus stand…).
  Future<void> _meetup(BuildContext context) async {
    final f = Friends.i;
    final pts = <LL>[
      for (final m in f.members)
        if (m.active || (m.me && m.hasPos)) m.ll,
    ];
    final my = app.trk.pos != null ? LL(app.trk.pos!.a, app.trk.pos!.o) : app.gpsPos?.ll;
    if (my != null && !f.members.any((m) => m.me && m.hasPos)) pts.add(my);
    if (pts.length < 2) {
      app.toast('At least two people need to share their location to find a meet-up point.');
      return;
    }
    final c = LL(pts.map((p) => p.a).reduce((x, y) => x + y) / pts.length, pts.map((p) => p.o).reduce((x, y) => x + y) / pts.length);
    setState(() => busy = true);
    final near = await PlaceFiles.nearBy(c.a, c.o, 3,
        RegExp(r'restaurant|cafe|coffee|tea|park|bus_station|bus stand|shopping|mall|temple|landmark|fuel|gas_station', caseSensitive: false),
        limit: 1);
    if (!mounted) return;
    setState(() => busy = false);
    final spot = near.isNotEmpty ? Place(n: near.first.$1.n, a: near.first.$1.a, o: near.first.$1.o) : Place(n: 'Meet-up point', a: c.a, o: c.o);
    MapExtras.i.set('meet', [XPt(spot.ll, 'M', '#00897b', label: spot.n)]);
    final link = 'https://www.google.com/maps/search/?api=1&query=${spot.a},${spot.o}';
    if (!context.mounted) return;
    await showModalBottomSheet(useSafeArea: true,
      context: context,
      backgroundColor: TG.card,
      builder: (c2) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(spot.n, style: const TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w800)),
            mu(near.isNotEmpty ? 'A place near the middle of the ${pts.length} of you' : 'The middle of the ${pts.length} of you', size: 12.5),
            gap(6),
            for (final m in f.members.where((m) => m.hasPos && (m.active || m.me)))
              mu('${m.me ? 'You' : m.short}: ${havLL(m.ll, spot.ll).toStringAsFixed(1)} km away', size: 12.5),
            gap(10),
            Wrap(spacing: 8, children: [
              FilledButton(
                  onPressed: () {
                    Navigator.pop(c2);
                    Navigator.of(context).maybePop();
                    app.focusOn(spot.a, spot.o);
                  },
                  child: const Text('Show on map')),
              OutlinedButton(
                  onPressed: () => SharePlus.instance.share(ShareParams(text: 'Let\'s meet at ${spot.n}: $link')), child: const Text('Share')),
            ]),
          ]),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- 💸 expenses
void openExpenses(BuildContext context) {
  final code = Friends.i.cur;
  if (code.isEmpty) return;
  showModalBottomSheet(useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => FractionallySizedBox(heightFactor: .88, child: _Expenses(code)));
}

class _Expenses extends StatefulWidget {
  final String code;
  const _Expenses(this.code);
  @override
  State<_Expenses> createState() => _ExpensesState();
}

class _ExpensesState extends State<_Expenses> {
  List<Expense> ex = [];
  List<(String, String)> mem = [];
  bool busy = true;
  final amt = TextEditingController(), note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    amt.dispose();
    note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => busy = true);
    try {
      final r = await Expenses.list(widget.code);
      ex = r.$1;
      mem = r.$2;
    } catch (e) {
      app.toast(errMsg(e, 'Could not load the expenses.'));
    }
    if (mounted) setState(() => busy = false);
  }

  String _name(String email) {
    final m = mem.where((x) => x.$1 == email).firstOrNull;
    final me = Auth.sess?.email.toLowerCase();
    if (email == me) return 'You';
    final n = m != null && m.$2.isNotEmpty ? m.$2 : email.split('@').first;
    return n.split(' ').first;
  }

  @override
  Widget build(BuildContext context) {
    final total = ex.fold<double>(0, (s, e) => s + e.amount);
    final bal = Expenses.balances(ex, mem);
    final st = Expenses.settle(bal);
    final me = Auth.sess?.email.toLowerCase() ?? '';
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 14, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: ListView(children: [
        Row(children: [
          Icon(Icons.receipt_long_outlined, color: TG.mk),
        gap(10),
        const Expanded(child: Text('Expenses', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
          if (busy) spin(16),
          IconButton(tooltip: 'Close', onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close)),
        ]),
        mu('Who paid what during the trip — split equally among the ${mem.length} people in ${Friends.i.group?.name ?? 'the group'}.', size: 12.5),
        gap(10),
        Row(children: [
          SizedBox(
              width: 110,
              child: TextField(
                  controller: amt,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'I paid ₹'))),
          gap(8),
          Expanded(child: TextField(controller: note, maxLength: 120, decoration: const InputDecoration(labelText: 'For (fuel, lunch…)', counterText: ''))),
          gap(8),
          FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final v = toD(amt.text.replaceAll(',', ''));
                      if (v <= 0) {
                        app.toast('Enter the amount');
                        return;
                      }
                      setState(() => busy = true);
                      try {
                        await Expenses.add(widget.code, v, note.text.trim());
                        amt.clear();
                        note.clear();
                      } catch (e) {
                        app.toast(errMsg(e, 'Could not add it.'));
                      }
                      await _load();
                    },
              child: const Text('Add')),
        ]),
        gap(12),
        if (ex.isNotEmpty) ...[
          Text('Total ${Budget.rupees(total)} · ${Budget.rupees(mem.isEmpty ? 0 : total / mem.length)} each',
              style: const TextStyle(fontWeight: FontWeight.w800)),
          gap(6),
          for (final b in bal.entries)
            mu('${_name(b.key)}: ${b.value >= 0 ? 'gets back' : 'owes'} ${Budget.rupees(b.value.abs())}', size: 12.5),
          if (st.isNotEmpty) ...[
            gap(8),
            const Text('To settle up', style: TextStyle(fontWeight: FontWeight.w700)),
            for (final s in st) Text('${_name(s.$1)} → ${_name(s.$2)}: ${Budget.rupees(s.$3)}'),
          ],
          const Divider(),
        ],
        if (!busy && ex.isEmpty) mu('Nothing added yet.'),
        for (final e in ex)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text('${_name(e.email)} paid ${Budget.rupees(e.amount)}', style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: mu('${e.note.isNotEmpty ? '${e.note} · ' : ''}${ftShort(e.t)}', size: 12),
            trailing: e.email == me
                ? IconButton(tooltip: 'Delete', 
                    onPressed: () async {
                      setState(() => busy = true);
                      try {
                        await Expenses.remove(widget.code, e.id);
                      } catch (_) {}
                      await _load();
                    },
                    icon: Icon(Icons.delete_outline, color: TG.coral, size: 20))
                : null,
          ),
      ]),
    );
  }
}
