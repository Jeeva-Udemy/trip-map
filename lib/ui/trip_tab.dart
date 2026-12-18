import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/static_data.dart';
import '../core/util.dart';
import '../services/backend.dart';
import '../services/geocode.dart';
import '../services/local_services.dart';
import '../services/net.dart';
import '../services/reviews.dart';
import 'ac_field.dart';
import 'app_select.dart';
import 'common.dart';
import 'trip_extras_ui.dart';
import 'help_sheet.dart';
import 'settings_sheet.dart';
import 'sheet_content.dart';

class TripTab extends StatefulWidget {
  const TripTab({super.key});
  @override
  State<TripTab> createState() => _TripTabState();
}

class _TripTabState extends State<TripTab> {
  final sC = TextEditingController(), dC = TextEditingController();
  String dF = today(), dT = today();
  int r = 10000;

  @override
  void initState() {
    super.initState();
    app.loadMine();
    tripPlannerFill = (n) => setState(() => dC.text = n);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: whenTab('trip'), // kept alive under the other tabs: redraws only while open
      builder: (context, _) {
        final a = app;
        // the place picker's main button stays at the bottom of the page while you tick places
        final d = a.tpD;
        final bar = a.tpShown && d != null && d.places.isNotEmpty;
        final n = a.tpSel.length;
        final nd = (Trip()
              ..dFrom = dF
              ..dTo = dT)
            .nDays;
        final list = RefreshIndicator(
          onRefresh: () async {
            if (Net.online) a.sync();
            await a.loadMine();
            seaComm = null;
            a.toast('Updated');
          },
          child: ListView(padding: EdgeInsets.fromLTRB(14, 10, 14, bar ? 110 : 100), children: [
            Row(children: [
              Expanded(child: pageTitle('Plan a trip')),
              IconButton(tooltip: 'Seasonal trip ideas', onPressed: () => openSeasonal(context), icon: const Icon(Icons.wb_sunny_outlined)),
              IconButton(tooltip: 'Help & support', onPressed: () => openHelp(context), icon: const Icon(Icons.help_outline)),
              ProfileButton(),
            ]),
            gap(6),
            TgCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(
                      child: DateField(
                          label: 'From date',
                          value: dF,
                          onChanged: (v) => setState(() {
                                dF = v;
                                if (dT.compareTo(dF) < 0) dT = dF;
                              }))),
                  gap(8),
                  Expanded(child: DateField(label: 'To date', value: dT, min: dF, onChanged: (v) => setState(() => dT = v))),
                ]),
                gap(10),
                // "My location" is offered in the suggestions under the field
                AcField(ctrl: sC, hint: 'Start place, e.g. Salem (empty = your location)'),
                gap(10),
                AcField(ctrl: dC, hint: 'Destination, e.g. Ooty'),
                gap(10),
                DropdownButtonFormField<int>(
                  initialValue: r,
                  decoration: const InputDecoration(labelText: 'Look for places within'),
                  items: const [
                    DropdownMenuItem(value: 5000, child: Text('5 km')),
                    DropdownMenuItem(value: 10000, child: Text('10 km')),
                    DropdownMenuItem(value: 20000, child: Text('20 km')),
                    DropdownMenuItem(value: 40000, child: Text('40 km')),
                  ],
                  onChanged: (v) => setState(() => r = v ?? 10000),
                ),
                gap(10),
                SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                        onPressed: a.busyN > 0 ? null : () => a.tFind(sC.text.trim(), dC.text.trim(), dF, dT, r),
                        icon: const Icon(Icons.travel_explore),
                        label: const Text('Find tourist places'))),
                if (a.tpMsg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: mu(a.tpMsg)),
              ]),
            ),
            if (a.tpShown) _results(),
            gap(8),
            const TemplatesCard(), // ready-made trips (one tap loads a planned trip)
            pageTitle('Your trips', size: TS.xl),
            gap(8),
            ..._trips(context),
            gap(10),
            Row(children: [
              Expanded(child: pageTitle('My place suggestions', size: TS.xl)),
              FilledButton.tonalIcon(
                  onPressed: startSuggest,
                  icon: const Icon(Icons.add_location_alt_outlined, size: 18),
                  label: const Text('Suggest')),
            ]),
            gap(8),
            ..._mySug(context),
          ]),
        );
        if (!bar) return list;
        return Stack(children: [
          list,
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: Material(
              color: TG.card,
              elevation: 8,
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                child: Row(children: [
                  Expanded(
                    child: Text(
                        n == 0
                            ? 'Tick the places you want'
                            : '$n place${n > 1 ? 's' : ''}${nd > 1 ? ' · $nd days, ~${(n / nd).ceil()} a day' : ''}',
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  FilledButton.icon(
                      onPressed: n == 0 ? null : () => a.tShow(dF, dT),
                      icon: const Icon(Icons.map_outlined, size: 18),
                      label: const Text('Show on map')),
                ]),
              ),
            ),
          ),
        ]);
      });

  Widget _results() {
    final a = app;
    final d = a.tpD;
    return TgCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (d == null) ...[
          Text(a.tpHead, style: const TextStyle(fontWeight: FontWeight.w700)),
          if (a.tpSrc != null) ...[gap(6), SrcChips(a.tpSrc!)],
          const Skel(5),
        ] else if (d.places.isEmpty)
          Text('No tourist places in our database around ${d.name} yet. Try a bigger radius.', style: const TextStyle(fontWeight: FontWeight.w700))
        else ...[
          Text('${d.places.length} places in ${d.name}${a.tpLive ? ' so far' : ''} — tick the ones you want to visit',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          if (a.tpLive && a.tpSrc != null) ...[gap(6), SrcChips(a.tpSrc!)],
          if (!a.tpLive && d.alts.isNotEmpty && a.tpQ.isNotEmpty)
            DidYouPlanner(d: d, q: a.tpQ, onPick: () {
              dC.text = a.tpQ;
              a.tFind(sC.text.trim(), dC.text.trim(), dF, dT, r);
            }),
          if (!a.tpLive && d.alts.isEmpty)
            mu('${a.tpFar}${a.tpPart ? 'Our database could not be reached, so this is the list saved on your phone.' : ''}', size: 12),
          // (the "Search all sources" link was removed — places come only from our database)
          Row(children: [
            OutlinedButton(
                onPressed: () => setState(() => a.tpSel = {for (final p in d.places) p.key: 1}), child: const Text('Select all')),
            gap(8),
            OutlinedButton(onPressed: () => setState(() => a.tpSel = {}), child: const Text('Clear')),
          ]),
          // nearest first — well-reviewed places count as a little closer
          for (final p in [...d.places]..sort((x, y) => (x.d - Reviews.i.bonusKm(x)).compareTo(y.d - Reviews.i.bonusKm(y))))
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              value: a.tpSel.containsKey(p.key),
              onChanged: (v) => setState(() => v == true ? a.tpSel[p.key] = 1 : a.tpSel.remove(p.key)),
              title: Text(p.n, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('${Reviews.i.of(p) != null ? '${Reviews.i.of(p)!.text} · ' : ''}${p.t}${LocalServices.i.needsPass(p) ? ' · gate pass needed' : ''}', style: TextStyle(color: TG.mu, fontSize: TS.s)),
              secondary: Text('${p.d.toStringAsFixed(1)} km from centre', style: const TextStyle(fontSize: TS.s)),
            ),
          if (a.tpLive) Row(children: [spin(), gap(8), mu('Still looking for more places…')]),
        ],
      ]),
    );
  }

  List<Widget> _trips(BuildContext context) {
    final a = app;
    final l = a.live().where((t) => t.status != 'done').toList()
      ..sort((x, y) {
        final c = x.dFrom.compareTo(y.dFrom);
        return c != 0 ? c : y.created.compareTo(x.created);
      });
    if (l.isEmpty) {
      return [
        const EmptyState(
            icon: Icons.luggage_outlined,
            text: 'No planned trips yet. Plan one above — it stays here until you finish it, then moves to History.'),
      ];
    }
    return [
      for (final t in l)
        Builder(builder: (_) {
          final on = a.dest != null && a.dest!.id == t.id;
          final st = t.tstatus;
          final v = t.visitedList.length, c = t.chosen.length;
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(color: TG.card, borderRadius: BorderRadius.circular(16), border: Border.all(color: TG.bd)),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => on ? a.go('map') : a.openTrip(t),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    CircleAvatar(
                        backgroundColor: TG.mk.withValues(alpha: .15), child: Icon(Icons.luggage_outlined, color: TG.mk)),
                    gap(12),
                    Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(
                            child: Text(t.titleText,
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: TS.l))),
                        gap(6),
                        Badge2(on ? 'On map' : st, green: on || st == 'Ongoing'),
                      ]),
                      gap(2),
                      iconText(Icons.event_note_outlined, '${t.range}${t.nDays > 1 ? ' · ${t.nDays} days' : ''}'),
                      gap(8),
                      // progress: places visited out of the places chosen
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                            value: c == 0 ? 0 : v / c, minHeight: 6, backgroundColor: TG.soft, color: TG.mk),
                      ),
                      gap(4),
                      mu('$v of $c places visited', size: TS.s),
                    ])),
                    PopupMenuButton<String>(
                      tooltip: 'More',
                      icon: const Icon(Icons.more_vert),
                      onSelected: (x) {
                        switch (x) {
                          case 'open':
                            on ? a.go('map') : a.openTrip(t);
                          case 'budget':
                            openBudget(context, t);
                          case 'finish':
                            a.finishTrip(t);
                          case 'del':
                            a.delTrip(t); // shows Undo
                        }
                      },
                      itemBuilder: (_) => [
                        menuItem('open', Icons.map_outlined, on ? 'Show on map' : 'Open on map'),
                        menuItem('budget', Icons.savings_outlined, 'Budget'),
                        menuItem('finish', Icons.flag_outlined, 'Finish trip'),
                        menuItem('del', Icons.delete_outline, 'Delete', color: TG.bad),
                      ],
                    ),
                  ]),
                ),
              ),
            ),
          );
        })
    ];
  }

  List<Widget> _mySug(BuildContext context) {
    final a = app;
    final out = <Widget>[];
    for (final mv in a.myPlaces().reversed) {
      final m = asMap(mv);
      out.add(_sugCard(toS(m['n']), '${toS(m['t'])}${toS(m['fee']).isNotEmpty ? ' · Entry ${toS(m['fee'])}' : ''}', 'Private', false,
          toI(m['created']), '', const [],
          extra: OutlinedButton(
              onPressed: () async {
                if (await uiConfirm(context, 'Delete this private place?', '“${toS(m['n'])}” and its photos on this device will be removed.',
                    'Delete',
                    danger: true)) {
                  a.delPrivate(m);
                  a.toast('Private place deleted');
                }
              },
              child: const Text('Delete'))));
    }
    final q = a.queued(), mine = a.mine();
    if (q.isEmpty && mine.isEmpty && out.isEmpty) {
      return [
        const EmptyState(
            icon: Icons.add_location_alt_outlined,
            text: 'Know a spot we are missing? Tap Suggest, drop a pin (or use your live location) and add photos or videos. An admin checks it, then it shows up for everyone.')
      ];
    }
    for (final x in q) {
      final r = asMap(x['req']);
      out.add(_sugCard(toS(r['name']), toS(r['category']), 'Waiting to send (offline)', false, toI(x['created']), '', const []));
    }
    const st = {
      'pending': ['Waiting for review', ''],
      'approved': ['Added', 'g'],
      'rejected': ['Not added', ''],
      'uploading': ['Upload incomplete', '']
    };
    for (final r in mine) {
      final s = st[r['status']] ?? [toS(r['status']), ''];
      final fe = r['kind'] == 'fee', tk = r['kind'] == 'time';
      final title = '${fe ? 'Entry fee · ' : tk ? 'Best time · ' : ''}${toS(r['name'])}';
      final sub = tk
          ? [seasTxt(toS(r['season'])), todTxt(toS(r['tod']))].where((x) => x.isNotEmpty).join(' · ')
          : fe
              ? toS(r['fee'])
              : '${toS(r['category'])}${r['ownership'] == 'private' ? ' · Private property' : ''}${toS(r['fee']).isNotEmpty ? ' · Entry ${toS(r['fee'])}' : ''}';
      final created = DateTime.tryParse(toS(r['created']))?.millisecondsSinceEpoch ?? toI(r['created']);
      out.add(_sugCard(title, sub, s[0], s[1] == 'g', created, toS(r['adminNote']), asList(r['media']).map(asMap).toList()));
    }
    return out;
  }

  Widget _sugCard(String n, String c, String st, bool green, int t, String note, List<Map<String, dynamic>> media, {Widget? extra}) {
    final im = media.where((m) => m['type'] == 'image').firstOrNull;
    return TgCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (im != null && Net.online)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: ClipRRect(borderRadius: BorderRadius.circular(8), child: netImg(Backend.dimg(toS(im['id']), 200), w: 56, h: 56)),
            ),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(n, style: const TextStyle(fontWeight: FontWeight.w700)),
            mu('$c · sent ${ft(t)}${note.isNotEmpty ? ' · Admin note: $note' : ''}', size: 12),
          ])),
          Badge2(st, green: green),
        ]),
        if (extra != null) Padding(padding: const EdgeInsets.only(top: 8), child: extra),
      ]),
    );
  }
}

/// Fills the destination box of the planner (used by Seasonal ideas → Plan trip).
void Function(String)? tripPlannerFill;

class DidYouPlanner extends StatelessWidget {
  final Trip d;
  final String q;
  final VoidCallback onPick;
  const DidYouPlanner({super.key, required this.d, required this.q, required this.onPick});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          mu('Showing ${d.label.isNotEmpty ? d.label : d.name} for “$q”. Not the right place?', size: 12.5),
          Wrap(spacing: 6, children: [
            for (final x in d.alts)
              TextButton(
                  onPressed: () {
                    Geo.fg[q.toLowerCase().trim()] = GeoResult(x.name, x.lat, x.lng, x.label);
                    onPick();
                  },
                  child: Text(x.label.isNotEmpty ? x.label : x.name)),
          ]),
        ]),
      );
}

// ---------------- Seasonal ideas ----------------
List<Map<String, dynamic>>? seaComm;

Future<void> _loadSeasonal() async {
  seaComm = [];
  if (!Backend.on || !Net.online) return;
  try {
    final j = await Backend.getAction('action=seasonal', ms: 12000);
    if (j['ok'] == true) seaComm = asList(j['places']).map(asMap).toList();
  } catch (_) {}
}

void openSeasonal(BuildContext context) {
  showAppSheet(useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => const FractionallySizedBox(heightFactor: .9, child: SeasonalSheet()));
}

class SeasonalSheet extends StatefulWidget {
  const SeasonalSheet({super.key});
  @override
  State<SeasonalSheet> createState() => _SeasonalSheetState();
}

class _SeasonalSheetState extends State<SeasonalSheet> {
  String? k;
  int n = 10;

  @override
  void initState() {
    super.initState();
    if (seaComm == null) {
      _loadSeasonal().then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = seasonOf();
    final kk = k ?? now;
    final s = sv(kk)!;
    const lt = {'s': 'summer', 'm': 'monsoon', 'a': 'autumn', 'w': 'winter'};
    final me = app.gpsPos;
    final l = <({String n, String st, double a, double o, List<String> s, String ty, String why, double? km})>[];
    for (final d in kDESTS) {
      l.add((n: d.n, st: d.st, a: d.a, o: d.o, s: d.s.split('').map((c) => lt[c] ?? '').toList(), ty: d.ty, why: d.why, km: null));
    }
    for (final c in seaComm ?? <Map<String, dynamic>>[]) {
      final a = toD(c['a'], double.nan), o = toD(c['o'], double.nan);
      if (!isFin(a) || !isFin(o)) continue;
      if (l.any((x) => x.n.toLowerCase() == toS(c['n']).toLowerCase() || hav(x.a, x.o, a, o) < 0.3)) continue;
      l.add((
        n: toS(c['n']),
        st: '',
        a: a,
        o: o,
        s: keysOf(toS(c['s'])),
        ty: '${toS(c['c']).isEmpty ? 'Place' : toS(c['c'])} · ★ community',
        why: toS(c['p']).isNotEmpty
            ? toS(c['p'])
            : (toS(c['t']).isNotEmpty ? 'Best in the ${todTxt(toS(c['t'])).toLowerCase()}' : 'Suggested by travellers'),
        km: null
      ));
    }
    var f = l.where((x) => x.s.contains(kk)).map((x) => (
          n: x.n,
          st: x.st,
          a: x.a,
          o: x.o,
          s: x.s,
          ty: x.ty,
          why: x.why,
          km: me != null ? hav(me.lat, me.lng, x.a, x.o) : null
        )).toList();
    if (me != null) f.sort((x, y) => x.km!.compareTo(y.km!));
    return ListView(padding: const EdgeInsets.all(16), children: [
      Row(children: [
        Icon(Icons.wb_sunny_outlined, color: TG.mk),
        gap(10),
        const Expanded(child: Text('Seasonal ideas', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
        IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
      ]),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final x in seas)
          ChoiceChip(
            avatar: Icon(x.icon, size: 18),
            showCheckmark: false,
            label: Text('${x.n}${x.k == now ? ' · now' : ''}\n${x.m}', textAlign: TextAlign.center, style: const TextStyle(fontSize: TS.s)),
            selected: x.k == kk,
            onSelected: (_) => setState(() {
              k = x.k;
              n = 10;
            }),
          )
      ]),
      gap(10),
      mu('${kk == now ? 'It is ${s.n.toLowerCase()} now. ' : ''}${f.length} place${f.length == 1 ? '' : 's'} at their best in ${s.n.toLowerCase()} (${s.m})'
          '${me != null ? ', nearest to you first.' : '. Allow location access to sort by distance.'}'),
      gap(8),
      if (f.isEmpty) mu('No ideas for this season yet.'),
      for (final x in f.take(n))
        TgCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(x.n, style: const TextStyle(fontWeight: FontWeight.w700)),
            mu('${[x.st, x.ty].where((s) => s.isNotEmpty).join(' · ')} — ${x.why}', size: 12.5),
            mu('Best: ${x.s.map((q) => sv(q)?.n ?? '').where((s) => s.isNotEmpty).join(', ')}'
                '${x.km != null ? ' · ${x.km! < 10 ? x.km!.toStringAsFixed(1) : x.km!.round()} km away' : ''}',
                size: 12),
            gap(6),
            Wrap(spacing: 8, children: [
              FilledButton(
                  onPressed: () {
                    Geo.fg[x.n.toLowerCase().trim()] = GeoResult(x.n, x.a, x.o, '${x.n}${x.st.isNotEmpty ? ', ${x.st}' : ''}');
                    Navigator.pop(context);
                    tripPlannerFill?.call(x.n);
                    app.toast('Destination set to ${x.n} — choose dates, then tap “Find tourist places”');
                  },
                  child: const Text('Plan trip')),
              OutlinedButton(
                  onPressed: () {
                    Geo.fg[x.n.toLowerCase().trim()] = GeoResult(x.n, x.a, x.o, '${x.n}${x.st.isNotEmpty ? ', ${x.st}' : ''}');
                    Navigator.pop(context);
                    app.qCtrl.text = x.n;
                    app.go('map');
                    app.search();
                  },
                  child: const Text('Map')),
            ]),
          ]),
        ),
      if (f.length > n) OutlinedButton(onPressed: () => setState(() => n += 10), child: Text('Show more (${f.length - n})')),
    ]);
  }
}
