import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart';
import '../services/details.dart';
import '../services/geocode.dart';
import '../services/day_plan.dart';
import '../services/live_share.dart';
import '../services/reviews.dart';
import '../services/routing.dart';
import '../state/app_state.dart';
import 'common.dart';
import 'friends_sheet.dart';
import 'detail_view.dart';
import 'nav_extras_ui.dart';
import 'route_extras_ui.dart';
import 'trip_extras_ui.dart';

/// The panel under the map: trip bar, routes, days, place lists and place details.
class SheetContent extends StatelessWidget {
  final ScrollController sc;
  final GestureDragUpdateCallback? onDrag;
  final GestureDragEndCallback? onDragEnd;
  final VoidCallback? onTap;
  const SheetContent({super.key, required this.sc, this.onDrag, this.onDragEnd, this.onTap});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final a = app;
          return ListView(controller: sc, padding: const EdgeInsets.fromLTRB(14, 0, 14, 120), children: [
            // the handle: drag it (or tap it) to move the panel up and down
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: onDrag,
              onVerticalDragEnd: onDragEnd,
              onTap: onTap,
              child: SizedBox(
                height: 26,
                child: Center(
                  child: Container(
                      width: 42, height: 5, decoration: BoxDecoration(color: TG.bd, borderRadius: BorderRadius.circular(3))),
                ),
              ),
            ),
            // Trip Mode off: no trip to save — just the road (like Google Maps)
            if (a.dest != null && a.tripMode) TripBar(a.dest!),
            if (a.dest != null && a.dest!.alts.isNotEmpty && a.dest!.q.isNotEmpty && !a.detailOpen) DidYou(a.dest!),
            if (a.detailOpen && a.detIdx >= 0 && a.detIdx < a.order.length)
              DetailView()
            else ...[
              if (a.dest?.from != null && a.route != null && a.route!.pts.isNotEmpty) RoutesPanel(),
              if (!a.tripMode && a.dest != null) ...[
                // Trip Mode off: just the road, like Google Maps
                if (a.route == null || a.route!.pts.isEmpty) DestCard(a.dest!),
              ] else ...[
              DayBar(),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(a.dest == null ? a.msg : (a.msgSrc != null && a.busy ? a.msg : a.listMsg()),
                      style: TextStyle(color: TG.mu, fontSize: 13)),
                  if (a.msgSrc != null && a.busy) ...[
                    gap(6),
                    SrcChips(a.msgSrc!),
                    if (a.msgCount > 0) mu('${a.msgCount} found so far', size: 12),
                  ],
                ]),
              ),
              ListTabs(),
              if (a.busy && a.dest == null) const Skel(4),
              if (a.tab == 'todo') TodoList(),
              if (a.tab == 'done') VisitedList(),
              if (a.tab == 'pick') PickList(),
              ],
            ],
          ]);
        },
      );
}

// ---------------- trip bar: title, dates, Google Maps, Save / Finish ----------------
class TripBar extends StatelessWidget {
  final Trip t;
  const TripBar(this.t, {super.key});

  @override
  Widget build(BuildContext context) {
    final a = app;
    final done = t.done;
    final nd = t.nDays;
    return Container(
      padding: const EdgeInsets.all(10),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t.titleText, style: const TextStyle(fontWeight: FontWeight.w700), maxLines: 2, overflow: TextOverflow.ellipsis),
          mu(t.draft
              ? 'Not saved yet · ${t.range}${nd > 1 ? ' · $nd days' : ''}'
              : '📅 ${t.range}${nd > 1 ? ' · $nd days' : ''}${done ? ' · ✅ Completed' : ''}',
              size: 12),
          // friends sharing their location right now: tap one for the distance and the road to them
          const FriendAvatars(),
        ])),
        gap(8),
        if (t.draft)
          FilledButton(onPressed: () => saveDraftDialog(context, t), child: const Text('💾 Save trip'))
        else
          (done || a.order.isEmpty || a.nextIdx() >= 0)
              ? OutlinedButton(
                  onPressed: () => done ? a.reopenTrip(t) : a.finishTrip(t),
                  child: Text(done ? '↺ Reopen' : '🏁 Finish trip'))
              : FilledButton(onPressed: () => a.finishTrip(t), child: const Text('🏁 Finish trip')),
        PopupMenuButton<String>(
          tooltip: 'More',
          icon: const Icon(Icons.more_vert),
          onSelected: (v) {
            switch (v) {
              case 'budget':
                openBudget(context, t);
              case 'photos':
                openPhotoDiary(context, t);
              case 'live':
                openLiveShare(context);
              case 'tpl':
                saveAsTemplate(context, t);
              case 'start':
                pickDayStart(context);
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'budget', child: Text('💰 Budget')),
            PopupMenuItem(value: 'photos', child: Text('📷 Photo diary${t.photos.isNotEmpty ? ' (${t.photos.length})' : ''}')),
            PopupMenuItem(value: 'live', child: Text(LiveShare.i.on ? '🆘 Sharing live trip…' : '🆘 Share live trip')),
            PopupMenuItem(value: 'start', child: Text('🕘 Day starts at ${DayPlan.clock(DayPlan.startMin)}')),
            if (signedInAdmin) const PopupMenuItem(value: 'tpl', child: Text('📋 Save as a ready-made trip')),
          ],
        ),
      ]),
    );
  }
}

Future<void> openGM(BuildContext context) async {
  final l = app.gmLinks();
  if (l.isEmpty) {
    app.toast('Choose some places first');
    return;
  }
  if (l.length == 1) {
    openUrl(l.first.url);
    return;
  }
  await uiModal(context,
      title: 'Open in Google Maps',
      msg: 'Google Maps takes up to 10 stops per route, so your trip is split${app.nDays() > 1 ? ' by day' : ''}. Open them one by one.',
      ok: 'Done',
      noCancel: true,
      body: Column(children: [
        for (final x in l)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${x.label} · ${x.n} stop${x.n > 1 ? 's' : ''}', style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(x.sub, maxLines: 2, overflow: TextOverflow.ellipsis),
            trailing: const Icon(Icons.open_in_new),
            onTap: () => openUrl(x.url),
          )
      ]));
}

Future<void> saveDraftDialog(BuildContext context, Trip t) async {
  final nm = TextEditingController(text: t.titleText);
  var f = t.dFrom.isNotEmpty ? t.dFrom : today(), to = t.dTo.isNotEmpty ? t.dTo : f;
  final ok = await uiModal(context,
      title: 'Save this trip',
      msg: 'It is added to Your trips with the places you chose, visited places and days — and backed up when you are signed in.',
      ok: 'Save trip',
      busy: 'Saving…',
      body: StatefulBuilder(
          builder: (ctx, set) => Column(children: [
                TextField(controller: nm, maxLength: 80, decoration: const InputDecoration(labelText: 'Trip name')),
                Row(children: [
                  Expanded(
                      child: DateField(
                          label: 'From',
                          value: f,
                          onChanged: (v) => set(() {
                                f = v;
                                if (to.compareTo(f) < 0) to = f;
                              }))),
                  gap(8),
                  Expanded(child: DateField(label: 'To', value: to, onChanged: (v) => set(() => to = v))),
                ]),
              ])),
      action: () {
        if (f.isEmpty || to.isEmpty) return 'Choose the dates.';
        if (to.compareTo(f) < 0) return '“To” must be on or after “From”.';
        app.saveDraft(t, nm.text.trim(), f, to);
        return null;
      });
  if (ok) app.toast('Saved to Your trips', btn: 'Open', ms: 6000, fn: () => app.go('trip'));
}

/// A date picker field (yyyy-mm-dd).
class DateField extends StatelessWidget {
  final String label, value;
  final ValueChanged<String> onChanged;
  final String? min;
  const DateField({super.key, required this.label, required this.value, required this.onChanged, this.min});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () async {
          final init = parseYmd(value) ?? DateTime.now();
          final first = parseYmd(min) ?? DateTime(2020);
          final d = await showDatePicker(
              context: context,
              initialDate: init.isBefore(first) ? first : init,
              firstDate: first,
              lastDate: DateTime(2100));
          if (d != null) onChanged(ymd(d));
        },
        child: InputDecorator(
          decoration: InputDecoration(labelText: label),
          child: Text(value.isEmpty ? 'Choose' : fd(value, true)),
        ),
      );
}

// ---------------- "Not the right place?" ----------------
class DidYou extends StatelessWidget {
  final Trip d;
  const DidYou(this.d, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.rich(TextSpan(style: TextStyle(color: TG.mu, fontSize: 13), children: [
            const TextSpan(text: 'Showing '),
            TextSpan(text: d.label.isNotEmpty ? d.label : d.name, style: TextStyle(color: TG.tx, fontWeight: FontWeight.w700)),
            TextSpan(text: ' for “${d.q}”. Not the right place?'),
          ])),
          gap(6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final x in d.alts)
              OutlinedButton(
                  onPressed: () {
                    Geo.fg[d.q.toLowerCase().trim()] = GeoResult(x.name, x.lat, x.lng, x.label);
                    app.qCtrl.text = d.q;
                    app.search();
                  },
                  child: Text(x.label.isNotEmpty ? x.label : x.name, style: const TextStyle(fontSize: 12.5))),
          ]),
        ]),
      );
}

// ---------------- route options: car alternatives, train, bus, bike ----------------
class RoutesPanel extends StatelessWidget {
  const RoutesPanel({super.key});

  Widget _alt(RouteAlt x, int k, bool sel, bool fastest, VoidCallback onTap, {bool best = false, bool ranked = false}) {
    final t = app.trafficInfo(x);
    final col = t.$1 == 'bad'
        ? TG.bad
        : t.$1 == 'mid'
            ? TG.warn
            : t.$1 == 'ok'
                ? TG.ok
                : TG.mu;
    return InkWell(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: sel ? TG.rt : TG.bd, width: sel ? 2 : 1)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(fmt(x.min), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            if (best) ...[gap(6), const Badge2('⭐ Best road', green: true)],
            if (fastest) ...[gap(6), Badge2('Fastest', green: !ranked)],
            gap(8),
            Expanded(child: mu('${x.km.toStringAsFixed(1)} km${x.via.isNotEmpty ? ' · via ${x.via}' : ''}', size: 12, maxLines: 2)),
          ]),
          gap(2),
          Text(t.$2, style: TextStyle(color: col, fontSize: 12)),
          if (ranked && x.major >= 0) ...[
            gap(2),
            Text(
                best
                    ? '🛣 Recommended · ${(x.major * 100).round()}% on highways / main roads'
                    : x.major < .5
                        ? '⚠ Mostly village / minor roads (${(x.major * 100).round()}% on main roads) — may be narrow or rough'
                        : '🛣 ${(x.major * 100).round()}% on highways / main roads',
                style: TextStyle(fontSize: 12, color: best ? TG.ok : (x.major < .5 ? TG.warn : TG.mu))),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final a = app;
    final d = a.dest!, r = a.route!;
    final al = r.alts.isNotEmpty ? r.alts : <RouteAlt>[r];
    final tt = a.trafficInfo(r);
    a.prefetchModes();
    final modeLbl = {'car': '🚗 ${fmt(r.min)} · ${r.km.toStringAsFixed(0)} km', 'train': '🚆 Train', 'bike': '🏍 Bike', 'bus': '🚌 Bus'};
    final sub = a.rcMode == 'car'
        ? '${d.stops.isNotEmpty ? '${d.stops.length} stop${d.stops.length > 1 ? 's' : ''} · ' : ''}${r.via.isNotEmpty ? 'via ${r.via} · ' : ''}${tt.$2}${al.length > 1 ? ' · ${al.length} routes' : ''}'
        : a.rcMode == 'bike'
            ? 'Two-wheeler routes'
            : 'Step-by-step directions';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: TG.bd)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // header: tap anywhere (or the arrow) to show/hide car · train · bus · bike
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _toggle(a),
          child: Row(children: [
            Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(TextSpan(children: [
                TextSpan(text: '${d.from!.name} → ${d.name}', style: const TextStyle(fontWeight: FontWeight.w700)),
                TextSpan(text: ' · ${modeLbl[a.rcMode]}'),
              ])),
              mu(sub, size: 12),
            ])),
            IconButton(tooltip: 'Refresh with live traffic', onPressed: a.refreshRoutes, icon: const Icon(Icons.refresh)),
            IconButton(
              tooltip: a.rcOpen ? 'Hide route options' : 'Show car, train, bus and bike routes',
              onPressed: () => _toggle(a),
              icon: AnimatedRotation(
                turns: a.rcOpen ? .5 : 0,
                duration: const Duration(milliseconds: 200),
                child: const Icon(Icons.expand_more, size: 28),
              ),
            ),
          ]),
        ),
        if (a.rcOpen) ...[
          gap(6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final m in [('car', '🚗 Car'), ('train', '🚆 Train'), ('bus', '🚌 Bus'), ('bike', '🏍 Bike')])
              ChoiceChip(
                label: Text('${m.$2}${a.modeTime(m.$1).isNotEmpty ? '\n${a.modeTime(m.$1)}' : ''}',
                    textAlign: TextAlign.center, style: const TextStyle(fontSize: 12.5)),
                selected: a.rcMode == m.$1,
                onSelected: (_) => a.setMode(m.$1),
              ),
          ]),
          gap(8),
          ..._modeBody(context),
        ],
      ]),
    );
  }

  void _toggle(AppState a) {
    a.rcOpen = !a.rcOpen;
    // open the panel far enough to actually see the route options
    if (a.rcOpen) a.sheet('full');
    a.notify();
  }

  List<Widget> _modeBody(BuildContext context) {
    final a = app;
    final r = a.route!, d = a.dest!;
    final al = r.alts.isNotEmpty ? r.alts : <RouteAlt>[r];
    if (a.rcMode == 'car') {
      return [
        for (var k = 0; k < al.length; k++)
          _alt(al[k], k, k == r.sel, al.length > 1 && k == Routing.fastestIdx(al), () {
            if (k != r.sel) a.pickAlt(k);
          }, best: k == 0 && Routing.ranked(al), ranked: Routing.ranked(al)),
        const AvoidChips(),
        ElevationCard(r.pts),
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: FilledButton.icon(
              onPressed: a.startNavigation,
              icon: const Icon(Icons.navigation),
              label: Text(a.nextIdx() >= 0 ? 'Start navigation · ${a.order[a.nextIdx()].p.n}' : 'Start navigation',
                  maxLines: 1, overflow: TextOverflow.ellipsis)),
        ),
        if (d.stops.isNotEmpty && r.legs.length == d.stops.length + 1)
          Column(children: [
            for (var i = 0; i < r.legs.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Expanded(
                      child: Text(
                          '${String.fromCharCode(65 + i)} ${[d.from!.name, ...d.stops.map((q) => q.name), d.name][i]} → ${String.fromCharCode(66 + i)} ${[d.from!.name, ...d.stops.map((q) => q.name), d.name][i + 1]}',
                          style: const TextStyle(fontSize: 12.5))),
                  Text(fmt(r.legs[i].min), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                  gap(6),
                  mu('${r.legs[i].km.toStringAsFixed(0)} km', size: 12),
                ]),
              )
          ]),
        if (r.src == 'tomtom') mu('Times include live traffic. Orange/red on the blue line = slow traffic. Tap ↻ before you leave.', size: 12),
      ];
    }
    final c = a.rcTr[a.mKey(a.rcMode)];
    if (c == null) {
      a.modeFetch(a.rcMode).then((_) => a.notify());
      return [
        Row(children: [
          spin(),
          gap(8),
          mu(a.rcMode == 'bike' ? 'Finding motorbike routes…' : 'Working out the ${a.rcMode} journey…')
        ])
      ];
    }
    if (c.err != null) return [mu(c.err!)];
    if (a.rcMode == 'bike') {
      return [
        for (var k = 0; k < a.bikeList.length; k++)
          _alt(a.bikeList[k], k, k == a.bikeSel, k == 0 && a.bikeList.length > 1, () {
            a.bikeSel = k;
            a.showModeOnMap('bike');
          }),
        mu('Two-wheeler routes${a.bikeList.isNotEmpty && a.bikeList.first.src == 'tomtom' ? ' with live traffic' : ''}. Tap a route to see it on the map.',
            size: 12),
      ];
    }
    return [
      Text('About ${fmt(c.dur)}', style: const TextStyle(fontWeight: FontWeight.w600)),
      gap(6),
      FlowList(c.flow),
      mu('${c.note}${d.stops.isNotEmpty ? ' Shown for the direct trip — your stops are not included.' : ''}', size: 12),
      gap(6),
      OutlinedButton(
          onPressed: () {
            a.showModeOnMap(a.rcMode);
            a.sheet('half');
          },
          child: const Text('Show on map')),
    ];
  }
}

class FlowList extends StatelessWidget {
  final List<FlowStep> f;
  const FlowList(this.f, {super.key});
  @override
  Widget build(BuildContext context) => Column(children: [
        for (final x in f)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(x.ic, style: const TextStyle(fontSize: 18)),
              gap(10),
              Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(x.t, style: const TextStyle(fontWeight: FontWeight.w600)),
                if (x.s.isNotEmpty) mu(x.s, size: 12),
                if (x.linkUrl != null)
                  InkWell(
                      onTap: () => openUrl(x.linkUrl!),
                      child: Text('${x.linkText} ↗', style: const TextStyle(color: TG.rt, fontSize: 12.5))),
              ])),
            ]),
          )
      ]);
}

// ---------------- day pills ----------------
class DayBar extends StatelessWidget {
  const DayBar({super.key});
  @override
  Widget build(BuildContext context) {
    final a = app;
    final nd = a.nDays();
    if (a.dest == null || nd < 2 || a.order.isEmpty) return const SizedBox.shrink();
    Widget pill(String l, int d, String? col) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ChoiceChip(
            avatar: col != null ? CircleAvatar(radius: 5, backgroundColor: hexColor(col)) : null,
            label: Text(l, style: const TextStyle(fontSize: 12.5)),
            selected: a.dayF == d,
            onSelected: (_) => a.showDay(d),
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(children: [
        pill('All $nd days', -1, null),
        for (var d = 0; d < nd; d++)
          pill('Day ${d + 1}${a.dayStats(d).n > 0 ? ' · ${a.dayStats(d).n}' : ''}', d, dayCol(d)),
        if (a.dest!.days.isNotEmpty) TextButton(onPressed: a.autoPlan, child: const Text('↺ Auto-plan')),
      ]),
    );
  }
}

// ---------------- To visit / Visited / Choose tabs ----------------
class ListTabs extends StatelessWidget {
  const ListTabs({super.key});
  @override
  Widget build(BuildContext context) {
    final a = app;
    var todo = 0;
    for (final o in a.order) {
      if (!a.isV(o.p)) todo++;
    }
    final vis = a.viewed.keys.where(a.inTrip).length;
    Widget t(String id, String l) => Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: ChoiceChip(
              label: Text(l, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12.5)),
              selected: a.tab == id,
              onSelected: (_) => a.setTab(id),
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        t('todo', 'To visit ($todo)'),
        t('done', 'Visited ($vis)'),
        t('pick', a.dest?.sel != null ? '☑ Choose (${a.active().length})' : '☑ Choose'),
      ]),
    );
  }
}

String _placeSub(Place p) {
  final ts = tripSeason();
  final rt = Reviews.i.of(p);
  return (rt != null ? '${rt.text} · ' : '') +
      p.t +
      (p.own == 'private' ? ' · 🔒 Private property' : '') +
      (p.fee.isNotEmpty ? ' · 🎟 ${p.fee}' : '') +
      (p.season.isNotEmpty ? ' · ${keysOf(p.season).contains(ts) ? '🗓 ' : '⚠ '}Best: ${seasTxt(p.season)}' : '');
}

class TodoList extends StatelessWidget {
  const TodoList({super.key});

  Widget _dayHead(BuildContext context, int d) {
    final a = app;
    final st = a.dayStats(d);
    final wx = dayWeather(d);
    final busy = st.min > 600 && st.v < st.n;
    final r = st.n == 0
        ? 'Free day — move places here with the Day menu'
        : st.v == st.n
            ? 'All ${st.n} visited ✓'
            : '${st.n} place${st.n > 1 ? 's' : ''} · ~${fmt(st.min)} incl. ~${fmt(st.drive)} travel${busy ? ' · busy day' : ''}';
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Row(children: [
        CircleAvatar(radius: 6, backgroundColor: hexColor(dayCol(d))),
        gap(8),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Day ${d + 1}', style: const TextStyle(fontWeight: FontWeight.w700)),
          mu(a.dayDate(d), size: 12),
        ]),
        gap(10),
        Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(r, textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: busy ? TG.warn : TG.mu)),
          if (wx.isNotEmpty) Text(wx, textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: wx.contains('rain likely') ? TG.warn : TG.mu)),
          if (st.n > 0)
            InkWell(
              onTap: () => openStayEat(context, d),
              child: const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Text('🏨 Stay · 🍽 Eat nearby ›', style: TextStyle(fontSize: 12, color: TG.rt, fontWeight: FontWeight.w600)),
              ),
            ),
        ])),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final a = app;
    final nd = a.nDays();
    final items = <Widget>[];
    final shownDays = <int>{};
    var lastDay = -1;
    var todo = 0;
    final plan = a.timePlan(); // arrive / leave times, opening hours, sunrise / sunset
    for (var i = 0; i < a.order.length; i++) {
      final o = a.order[i];
      if (a.isV(o.p)) continue;
      todo++;
      if (nd > 1 && a.dayF >= 0 && o.day != a.dayF) continue;
      if (nd > 1 && o.day != lastDay) {
        lastDay = o.day;
        shownDays.add(o.day);
        items.add(_dayHead(context, o.day));
      }
      final l = a.tour != null && i < a.tour!.legs.length ? a.tour!.legs[i] : null;
      final rd = l != null && !l.straight;
      final sl = i < plan.length ? plan[i] : null;
      items.add(PlaceRow(
        num: '${i + 1}',
        color: nd > 1 ? hexColor(dayCol(o.day)) : TG.mk,
        title: o.p.n,
        sub: _placeSub(o.p),
        hint: sl != null ? '🕘 ${slotText(sl)}${sl.warn.isNotEmpty ? ' · ${sl.bad ? '⚠ ' : ''}${sl.warn}' : ''}' : 'Tap for photos, video & directions',
        right1: a.distTxt(o.p),
        right2: '${rd ? '${l.km.toStringAsFixed(1)} km' : '≈ ${o.leg.toStringAsFixed(1)} km'} from ${i > 0 ? '#$i' : 'start'}${rd ? ' · ${fmt(l.min)}' : ''}',
        selected: i == a.selected,
        extra: nd > 1
            ? DropdownButton<int>(
                isDense: true,
                value: o.day,
                underline: const SizedBox.shrink(),
                style: TextStyle(fontSize: 12, color: TG.tx),
                items: [
                  for (var d = 0; d < nd; d++) DropdownMenuItem(value: d, child: Text('Day ${d + 1} · ${a.dayDate(d)}'))
                ],
                onChanged: (v) {
                  if (v != null) a.setDay(o.p, v);
                })
            : null,
        onTap: () {
          a.selected = i;
          a.render();
          a.showDetail(i);
        },
      ));
    }
    if (nd > 1) {
      for (var d = 0; d < nd; d++) {
        final ds = a.dayStats(d);
        if ((a.dayF < 0 || a.dayF == d) && (ds.n == 0 || ds.v == ds.n) && !shownDays.contains(d)) {
          items.add(_dayHead(context, d));
        }
      }
    }
    if (a.order.isNotEmpty && todo == 0) {
      return Padding(
          padding: const EdgeInsets.all(16),
          child: mu('All chosen places are visited 🎉 Tap “🏁 Finish trip” above to save this trip to History.'));
    }
    return Column(children: items);
  }
}

class PlaceRow extends StatelessWidget {
  final String num, title, sub, hint, right1, right2;
  final Color color;
  final bool selected;
  final Widget? extra;
  final VoidCallback onTap;
  const PlaceRow(
      {super.key,
      required this.num,
      required this.color,
      required this.title,
      required this.sub,
      this.hint = '',
      this.right1 = '',
      this.right2 = '',
      this.selected = false,
      this.extra,
      required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
          decoration: BoxDecoration(
              color: selected ? TG.soft : null,
              borderRadius: BorderRadius.circular(12),
              border: Border(bottom: BorderSide(color: TG.bd, width: .5))),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CircleAvatar(
                radius: 14,
                backgroundColor: color,
                child: Text(num, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700))),
            gap(10),
            Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (sub.isNotEmpty) mu(sub, size: 12),
              if (hint.isNotEmpty) mu(hint, size: 11.5),
              if (extra != null) extra!,
            ])),
            gap(6),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (right1.isNotEmpty) Text(right1, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              if (right2.isNotEmpty)
                SizedBox(width: 120, child: Text(right2, textAlign: TextAlign.right, style: TextStyle(fontSize: 11.5, color: TG.mu))),
            ]),
          ]),
        ),
      );
}

class VisitedList extends StatelessWidget {
  const VisitedList({super.key});
  @override
  Widget build(BuildContext context) {
    final a = app;
    final ks = a.viewed.keys.where(a.inTrip).toList()..sort((x, y) => a.viewed[y]!.t.compareTo(a.viewed[x]!.t));
    if (ks.isEmpty) {
      return Padding(
          padding: const EdgeInsets.all(16),
          child: mu(a.dest != null
              ? 'No places visited on this trip yet. Open a place and tap “✓ Mark as viewed”.'
              : 'Search a destination to start a trip.'));
    }
    return Column(children: [
      for (final k in ks)
        Builder(builder: (_) {
          final v = a.viewed[k]!;
          final ix = a.idxOf(k);
          return PlaceRow(
            num: ix >= 0 ? '${ix + 1}' : '✓',
            color: TG.ok,
            title: v.n,
            sub: [v.d, if (v.t > 0) ftShort(v.t)].where((s) => s.isNotEmpty).join(' · '),
            hint: ix >= 0 ? 'Tap for details & directions' : 'Tap to show on map',
            extra: Align(
              alignment: Alignment.centerLeft,
              child: TextButton(onPressed: () => a.unvisit(k), child: const Text('↩ Not visited')),
            ),
            onTap: () {
              if (ix >= 0) {
                a.selected = ix;
                a.render();
                a.showDetail(ix);
              } else {
                a.focusOn(v.a, v.o);
              }
            },
          );
        }),
    ]);
  }
}

class PickList extends StatefulWidget {
  const PickList({super.key});
  @override
  State<PickList> createState() => _PickListState();
}

class _PickListState extends State<PickList> {
  @override
  Widget build(BuildContext context) {
    final a = app;
    if (a.dest == null || a.places.isEmpty) return Padding(padding: const EdgeInsets.all(16), child: mu('Search a destination first.'));
    final n = a.pickSel.length;
    final ps = [...a.places]..sort((x, y) => a.dkm(x).compareTo(a.dkm(y)));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 6, children: [
        FilledButton(onPressed: n == 0 ? null : a.applyPick, child: Text('✓ Show $n selected')),
        OutlinedButton(
            onPressed: () => setState(() => a.pickSel = {for (final p in a.places) p.key: 1}), child: const Text('Select all')),
        OutlinedButton(onPressed: () => setState(() => a.pickSel = {}), child: const Text('Clear')),
      ]),
      gap(6),
      mu('Tick only the places you want to visit, then tap “Show selected”. The trip is re-planned — order, numbers, road route and distances — using just those places.',
          size: 12),
      for (final p in ps)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: a.pickSel.containsKey(p.key),
          onChanged: (v) => setState(() => v == true ? a.pickSel[p.key] = 1 : a.pickSel.remove(p.key)),
          title: Text(p.n, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text('${p.t}${a.isV(p) ? ' · visited' : ''}', style: TextStyle(color: TG.mu, fontSize: 12)),
          secondary: Text(a.distTxt(p), style: const TextStyle(fontSize: 12)),
          controlAffinity: ListTileControlAffinity.leading,
        ),
    ]);
  }
}


// ---------------- Trip Mode off, no road route (yet): the destination itself ----------------
class DestCard extends StatelessWidget {
  final Trip d;
  const DestCard(this.d, {super.key});
  @override
  Widget build(BuildContext context) {
    final a = app;
    final f = d.from;
    final km = f == null ? null : hav(f.lat, f.lng, d.lat, d.lng);
    return Container(
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('📍 ${d.label.isNotEmpty ? d.label : d.name}',
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15), maxLines: 2, overflow: TextOverflow.ellipsis),
        gap(4),
        mu(f == null
            ? 'Turn on location (or type a start) to get the road route.'
            : a.busy
                ? 'Finding the road route…'
                : '${km! < 1 ? '${(km * 1000).round()} m' : '${km.toStringAsFixed(1)} km'} in a straight line from ${f.name} · no road route found',
            size: 12.5),
        if (f != null && !a.busy) ...[
          gap(8),
          Wrap(spacing: 8, children: [
            FilledButton.icon(onPressed: a.search, icon: const Icon(Icons.refresh, size: 18), label: const Text('Try the route again')),
            OutlinedButton.icon(
                onPressed: () => openUrl('https://www.google.com/maps/dir/?api=1&destination=${d.lat},${d.lng}'),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('Google Maps')),
          ]),
        ],
      ]),
    );
  }
}
