import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../core/place_types.dart';
import '../core/util.dart';
import '../services/details.dart';
import '../services/geocode.dart';
import '../services/day_plan.dart';
import '../services/live_share.dart';
import '../services/local_services.dart';
import '../services/reviews.dart';
import '../services/routing.dart';
import '../state/app_state.dart';
import 'common.dart';
import 'friends_sheet.dart';
import 'detail_view.dart';
import 'nav_extras_ui.dart';
import 'route_extras_ui.dart';
import 'services_ui.dart';
import 'settings_sheet.dart';
import 'trip_video_3d_sheet.dart';
import 'trip_video_sheet.dart';
import 'trip_extras_ui.dart';

/// The panel under the map (a side panel on wide screens): a fixed header (handle, trip summary, days, tabs)
/// and below it routes, place lists or one place's details.
class SheetContent extends StatelessWidget {
  final ScrollController sc;

  /// Drawn as the side panel of a wide screen: no drag handle.
  final bool side;
  final GestureDragUpdateCallback? onDrag;
  final GestureDragEndCallback? onDragEnd;
  final VoidCallback? onTap;
  const SheetContent({super.key, required this.sc, this.side = false, this.onDrag, this.onDragEnd, this.onTap});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final a = app;
          final detail = a.detailOpen && a.detIdx >= 0 && a.detIdx < a.order.length;
          final tripList = !detail && a.dest != null && a.tripMode;
          final hasRoute = a.dest?.from != null && a.route != null && a.route!.pts.isNotEmpty;
          // ---- the header: stays at the top while the list scrolls; dragging it always moves the panel ----
          final header = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate: onDrag,
            onVerticalDragEnd: onDragEnd,
            child: ColoredBox(
              color: TG.card,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (side)
                    gap(10)
                  else
                    // the handle: drag it (or tap it) to move the panel up and down
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onTap,
                      child: SizedBox(
                        height: 28,
                        child: Center(
                          child: Container(
                              width: 40, height: 5, decoration: BoxDecoration(color: TG.bd, borderRadius: BorderRadius.circular(3))),
                        ),
                      ),
                    ),
                  // Trip Mode off: no trip to save — just the road (like Google Maps)
                  if (a.dest != null && a.tripMode) TripBar(a.dest!),
                  if (a.dest == null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(children: [
                        Icon(Icons.explore_outlined, color: TG.mk),
                        gap(10),
                        Expanded(child: Text(plainMsg(a.msg), maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(color: TG.mu, fontSize: TS.m))),
                      ]),
                    ),
                  if (tripList) ...[DayBar(), ListTabs(), const TypeFilter()],
                ]),
              ),
            ),
          );
          // ---- the scrolling part ----
          final body = <Widget>[
            if (a.dest != null && a.dest!.alts.isNotEmpty && a.dest!.q.isNotEmpty && !detail) DidYou(a.dest!),
            if (detail)
              DetailView()
            else ...[
              if (hasRoute) RoutesPanel(),
              // a completed trip is only looked at (or made into a video): no navigation until it is reopened
              if (hasRoute && a.rcMode == 'car' && !(a.dest?.done ?? false))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: TG.rt, minimumSize: const Size.fromHeight(48)),
                    onPressed: a.startNavigation,
                    icon: const Icon(Icons.navigation),
                    label: Text(
                        a.nextIdx() >= 0 && a.tripMode ? 'Start · ${a.order[a.nextIdx()].p.n}' : 'Start navigation',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                  ),
                ),
              if (!a.tripMode && a.dest != null) ...[
                // Trip Mode off: just the road, like Google Maps
                if (!hasRoute) DestCard(a.dest!),
              ] else if (a.dest == null) ...[
                if (a.busy) const Skel(4) else _Start(),
              ] else ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(
                        child: Text(plainMsg(a.msgSrc != null && a.busy ? a.msg : a.listMsg()), style: TextStyle(color: TG.mu, fontSize: TS.m)),
                      ),
                      gap(8),
                      RadiusChip(),
                    ]),
                    if (a.msgSrc != null && a.busy) ...[
                      gap(6),
                      SrcChips(a.msgSrc!),
                      if (a.msgCount > 0) mu('${a.msgCount} found so far', size: TS.s),
                    ],
                  ]),
                ),
                if (a.tab == 'todo') TripServices(a.dest!), // gate passes to book, rentals, guides
                // a completed trip can't be changed: "Choose" is off (shows the list) until it is reopened
                if (a.tab == 'todo' || (a.tab == 'pick' && (a.dest?.done ?? false))) TodoList(),
                if (a.tab == 'done') VisitedList(),
                if (a.tab == 'pick' && !(a.dest?.done ?? false)) PickList(),
              ],
            ],
          ];
          final list = CustomScrollView(controller: sc, slivers: [
            PinnedHeaderSliver(child: header),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 120),
              sliver: SliverToBoxAdapter(
                // list ↔ place details: a short fade and slide instead of a jump
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: SlideTransition(
                        position: Tween(begin: const Offset(.04, 0), end: Offset.zero).animate(anim), child: child),
                  ),
                  layoutBuilder: (cur, prev) =>
                      Stack(alignment: Alignment.topCenter, children: [...prev, if (cur != null) cur]),
                  child: KeyedSubtree(
                    key: ValueKey(detail ? 'detail-${a.detIdx}' : 'list'),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: body),
                  ),
                ),
              ),
            ),
          ]);
          return list;
        },
      );
}

/// No destination yet: what to do first.
class _Start extends StatelessWidget {
  const _Start();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(children: [
          Icon(Icons.travel_explore, size: 44, color: TG.mu.withValues(alpha: .7)),
          gap(10),
          Text('Search a destination above, or plan a full trip with dates and places.',
              textAlign: TextAlign.center, style: TextStyle(color: TG.mu, fontSize: TS.m)),
          gap(14),
          Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(onPressed: () => app.go('trip'), icon: const Icon(Icons.luggage_outlined), label: const Text('Plan a trip')),
            OutlinedButton.icon(
                onPressed: startSuggest, icon: const Icon(Icons.add_location_alt_outlined), label: const Text('Suggest a place')),
          ]),
        ]),
      );
}

/// "10 km ▾": how far around the destination to look for places (searches again when changed).
class RadiusChip extends StatelessWidget {
  const RadiusChip({super.key});
  @override
  Widget build(BuildContext context) {
    final a = app;
    return PopupMenuButton<int>(
      tooltip: 'How far to look for places',
      initialValue: a.radius,
      onSelected: (v) {
        a.radius = v;
        if (a.dest != null && a.qCtrl.text.trim().isNotEmpty && !a.busy) {
          a.search();
        } else {
          a.notify();
        }
      },
      itemBuilder: (_) => [for (final k in const [5, 10, 20, 40]) PopupMenuItem(value: k * 1000, child: Text('Within $k km'))],
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), border: Border.all(color: TG.bd)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.radar, size: 16, color: TG.mu),
          gap(4),
          Text('${a.radius ~/ 1000} km', style: const TextStyle(fontSize: TS.s, fontWeight: FontWeight.w600)),
          Icon(Icons.arrow_drop_down, size: 18, color: TG.mu),
        ]),
      ),
    );
  }
}

/// A menu row with an icon.
PopupMenuItem<String> menuItem(String v, IconData ic, String t, {Color? color}) => PopupMenuItem(
      value: v,
      child: Row(children: [Icon(ic, size: 20, color: color ?? TG.tx), gap(12), Expanded(child: Text(t))]),
    );

// ---------------- trip bar: title, dates, next place, main action ----------------
class TripBar extends StatelessWidget {
  final Trip t;
  const TripBar(this.t, {super.key});

  @override
  Widget build(BuildContext context) {
    final a = app;
    final done = t.done;
    final nd = t.nDays;
    final next = a.nextIdx();
    // Finish is the main button only once every chosen place is visited; before that it sits in the menu
    final ready = !t.draft && !done && a.order.isNotEmpty && next < 0;
    final meta = t.draft
        ? 'Not saved yet · ${t.range}${nd > 1 ? ' · $nd days' : ''}'
        : '${t.range}${nd > 1 ? ' · $nd days' : ''}${done ? ' · Completed' : ''}';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t.titleText, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: TS.l), maxLines: 1, overflow: TextOverflow.ellipsis),
          iconText(done ? Icons.check_circle_outline : Icons.event_note_outlined, meta, color: done ? TG.ok : null),
          if (!done && next >= 0 && next < a.order.length)
            iconText(Icons.near_me_outlined, 'Next: ${a.order[next].p.n} · ${a.distTxt(a.order[next].p)}', color: TG.mk),
          // friends sharing their location right now: tap one for the distance and the road to them
          const FriendAvatars(),
        ])),
        gap(6),
        if (t.draft)
          FilledButton.icon(
              onPressed: () => saveDraftDialog(context, t), icon: const Icon(Icons.save_outlined, size: 18), label: const Text('Save'))
        else if (done)
          OutlinedButton.icon(onPressed: () => a.reopenTrip(t), icon: const Icon(Icons.undo, size: 18), label: const Text('Reopen'))
        else if (ready)
          FilledButton.icon(onPressed: () => a.finishTrip(t), icon: const Icon(Icons.flag, size: 18), label: const Text('Finish')),
        // share the live trip (SOS): kept in sight, not hidden in the menu
        ListenableBuilder(
          listenable: LiveShare.i,
          builder: (_, __) => IconButton(
            tooltip: LiveShare.i.on ? 'Sharing your live trip' : 'Share live trip (SOS)',
            onPressed: () => openLiveShare(context),
            icon: Icon(Icons.share_location, color: LiveShare.i.on ? TG.bad : TG.tx),
          ),
        ),
        PopupMenuButton<String>(
          tooltip: 'More',
          icon: const Icon(Icons.more_vert),
          onSelected: (v) {
            switch (v) {
              case 'budget':
                openBudget(context, t);
              case 'photos':
                openPhotoDiary(context, t);
              case 'finish':
                a.finishTrip(t);
              case 'video':
                openTripVideo(context);
              case 'video3d':
                openTripVideo3D(context);
              case 'gm':
                openGM(context);
              case 'tpl':
                saveAsTemplate(context, t);
              case 'start':
                pickDayStart(context);
            }
          },
          itemBuilder: (_) => [
            menuItem('budget', Icons.savings_outlined, 'Budget'),
            menuItem('photos', Icons.photo_library_outlined, 'Photo diary${t.photos.isNotEmpty ? ' (${t.photos.length})' : ''}'),
            menuItem('start', Icons.schedule, 'Day starts at ${DayPlan.clock(DayPlan.startMin)}'),
            menuItem('gm', Icons.open_in_new, 'Open in Google Maps'),
            if (done) ...[
              menuItem('video', Icons.movie_creation_outlined, 'Make a trip video'),
              menuItem('video3d', Icons.view_in_ar, '3D trip video (street views)'),
            ],
            if (!t.draft && !done && !ready) menuItem('finish', Icons.flag_outlined, 'Finish trip'),
            if (signedInAdmin) menuItem('tpl', Icons.content_copy, 'Save as a ready-made trip'),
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
  if (!ok) return;
  app.toast('Saved to Your trips', btn: 'Open', ms: 6000, fn: () => app.go('trip'));
  app.passCheck(t);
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
          Text.rich(TextSpan(style: TextStyle(color: TG.mu, fontSize: TS.m), children: [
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
                  child: Text(x.label.isNotEmpty ? x.label : x.name, style: const TextStyle(fontSize: TS.m))),
          ]),
        ]),
      );
}

// ---------------- route options: car alternatives, train, bus, bike ----------------
class RoutesPanel extends StatelessWidget {
  const RoutesPanel({super.key});

  Widget _alt(RouteAlt x, int k, bool sel, bool fastest, VoidCallback onTap,
      {bool best = false, bool ranked = false, bool shortest = false}) {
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
            Text(fmt(x.min), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: TS.l)),
            if (best) ...[gap(6), const Badge2('Best road', green: true)],
            if (fastest) ...[gap(6), Badge2('Fastest', green: Routing.pref() == 'fast')],
            if (shortest) ...[gap(6), Badge2('Shortest', green: Routing.pref() == 'short')],
            gap(8),
            Expanded(child: mu('${x.km.toStringAsFixed(1)} km${x.via.isNotEmpty ? ' · via ${x.via}' : ''}', size: 12, maxLines: 2)),
          ]),
          gap(2),
          Text(t.$2, style: TextStyle(color: col, fontSize: TS.s)),
          if (ranked && x.major >= 0) ...[
            gap(2),
            iconText(
                x.major < .5 && !best ? Icons.warning_amber_rounded : Icons.add_road,
                best
                    ? 'Recommended · ${(x.major * 100).round()}% on highways / main roads'
                    : x.major < .5
                        ? 'Mostly village / minor roads (${(x.major * 100).round()}% on main roads) — may be narrow or rough'
                        : '${(x.major * 100).round()}% on highways / main roads',
                color: best ? TG.ok : (x.major < .5 ? TG.warn : TG.mu)),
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
    final modeLbl = {'car': '${fmt(r.min)} · ${r.km.toStringAsFixed(0)} km', 'train': 'Train', 'bike': 'Two-wheeler', 'bus': 'Bus'};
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
            Icon(routeModeIcon(a.rcMode), color: TG.rt),
            gap(10),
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
            for (final m in [('car', 'Car'), ('train', 'Train'), ('bus', 'Bus'), ('bike', 'Two-wheeler')])
              ChoiceChip(
                avatar: Icon(routeModeIcon(m.$1), size: 18),
                showCheckmark: false,
                label: Text('${m.$2}${a.modeTime(m.$1).isNotEmpty ? '\n${a.modeTime(m.$1)}' : ''}',
                    textAlign: TextAlign.center, style: const TextStyle(fontSize: TS.m)),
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
          },
              best: k == 0 && Routing.pref() == 'main' && Routing.ranked(al),
              ranked: Routing.ranked(al),
              shortest: al.length > 1 &&
                  k == Routing.shortestIdx(al) &&
                  al[Routing.shortestIdx(al)].km < al[Routing.fastestIdx(al)].km - .5),
        const AvoidChips(),
        ElevationCard(r.pts),
        if (d.stops.isNotEmpty && r.legs.length == d.stops.length + 1)
          Column(children: [
            for (var i = 0; i < r.legs.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Expanded(
                      child: Text(
                          '${String.fromCharCode(65 + i)} ${[d.from!.name, ...d.stops.map((q) => q.name), d.name][i]} → ${String.fromCharCode(66 + i)} ${[d.from!.name, ...d.stops.map((q) => q.name), d.name][i + 1]}',
                          style: const TextStyle(fontSize: TS.m))),
                  Text(fmt(r.legs[i].min), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: TS.m)),
                  gap(6),
                  mu('${r.legs[i].km.toStringAsFixed(0)} km', size: 12),
                ]),
              )
          ]),
        if (r.src == 'tomtom') mu('Times include live traffic. Orange / red on the blue line = slow traffic. Tap refresh before you leave.', size: 12),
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
      OutlinedButton.icon(
          onPressed: () {
            a.showModeOnMap(a.rcMode);
            a.sheet('half');
          },
          icon: const Icon(Icons.map_outlined, size: 18),
          label: const Text('Show on map')),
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
              CircleAvatar(radius: 16, backgroundColor: TG.soft, child: Icon(emojiIcon(x.ic), size: 18, color: TG.tx)),
              gap(10),
              Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(x.t, style: const TextStyle(fontWeight: FontWeight.w600)),
                if (x.s.isNotEmpty) mu(x.s, size: 12),
                if (x.linkUrl != null)
                  InkWell(
                      onTap: () => openUrl(x.linkUrl!),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text('${x.linkText} ', style: const TextStyle(color: TG.rt, fontSize: TS.m)),
                        const Icon(Icons.open_in_new, size: 14, color: TG.rt),
                      ])),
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
            label: Text(l, style: const TextStyle(fontSize: TS.m)),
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
        if (a.dest!.days.isNotEmpty)
          TextButton.icon(onPressed: a.autoPlan, icon: const Icon(Icons.auto_awesome_outlined, size: 18), label: const Text('Auto-plan')),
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
    final done = a.dest?.done ?? false;
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 8),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: 'todo', label: Text('To visit ($todo)', maxLines: 1)),
            ButtonSegment(value: 'done', label: Text('Visited ($vis)', maxLines: 1)),
            ButtonSegment(
                value: 'pick',
                enabled: !done, // a completed trip: reopen it to change its places
                tooltip: done ? 'Reopen the trip to change its places' : null,
                label: Text(a.dest?.sel != null ? 'Choose (${a.active().length})' : 'Choose', maxLines: 1)),
          ],
          selected: {done && a.tab == 'pick' ? 'todo' : a.tab},
          onSelectionChanged: (v) => a.setTab(v.first),
        ),
      ),
    );
  }
}

/// The icon for a place's category (temple, waterfall, beach…).
IconData catIcon(String t) {
  final k = t.toLowerCase();
  if (k.contains('temple') || k.contains('worship') || k.contains('church') || k.contains('mosque')) return Icons.temple_hindu_outlined;
  if (k.contains('water') || k.contains('falls') || k.contains('lake') || k.contains('dam')) return Icons.water_drop_outlined;
  if (k.contains('museum') || k.contains('gallery')) return Icons.museum_outlined;
  if (k.contains('beach')) return Icons.beach_access_outlined;
  if (k.contains('view') || k.contains('peak') || k.contains('hill')) return Icons.landscape_outlined;
  if (k.contains('park') || k.contains('garden') || k.contains('zoo') || k.contains('forest')) return Icons.park_outlined;
  if (k.contains('fort') || k.contains('palace') || k.contains('monument') || k.contains('historic')) return Icons.account_balance_outlined;
  return Icons.attractions_outlined;
}

/// Rating, category, fee, best season and private property as small icons (instead of one long "·" line).
List<Widget> placeMeta(Place p) {
  final ts = tripSeason();
  final rt = Reviews.i.of(p);
  final good = keysOf(p.season).contains(ts);
  return [
    if (rt != null) iconText(Icons.star_rounded, rt.text.replaceFirst('★ ', ''), color: const Color(0xFFE8A70A)),
    iconText(catIcon(p.t), p.t),
    if (!(app.dest?.done ?? false) && LocalServices.i.needsPass(p, app.dest)) iconText(Icons.confirmation_number_outlined, 'Gate pass needed', color: TG.warn),
    if (p.own == 'private') iconText(Icons.lock_outline, 'Private property'),
    if (p.fee.isNotEmpty) iconText(Icons.confirmation_number_outlined, p.fee),
    if (p.season.isNotEmpty)
      iconText(good ? Icons.event_available : Icons.warning_amber_rounded, 'Best: ${seasTxt(p.season)}', color: good ? null : TG.warn),
  ];
}

class TodoList extends StatelessWidget {
  const TodoList({super.key});

  Widget _dayHead(BuildContext context, int d) {
    final a = app;
    final st = a.dayStats(d);
    final wx = dayWeather(d);
    final fit = a.dayFit(d, a.timePlan());
    final busy = fit.extra.isNotEmpty || (st.min > 600 && st.v < st.n);
    final r = st.n == 0
        ? 'Free day — move places here with the Day menu'
        : st.v == st.n
            ? 'All ${st.n} visited'
            : '${st.n} place${st.n > 1 ? 's' : ''} · ~${fmt(st.min)} incl. ~${fmt(st.drive)} travel'
                '${fit.extra.isNotEmpty ? ' · ${fit.left.length - fit.extra.length} of ${fit.left.length} fit' : busy ? ' · busy day' : ''}';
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
          Text(r, textAlign: TextAlign.right, style: TextStyle(fontSize: TS.s, color: busy ? TG.warn : TG.mu)),
          if (wx.isNotEmpty) Text(wx, textAlign: TextAlign.right, style: TextStyle(fontSize: TS.s, color: wx.contains('rain likely') ? TG.warn : TG.mu)),
          if (st.n > 0)
            InkWell(
              onTap: () => openStayEat(context, d),
              child: const Padding(
                padding: EdgeInsets.symmetric(vertical: 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.hotel_outlined, size: 16, color: TG.rt),
                  SizedBox(width: 4),
                  Text('Stay & eat nearby', style: TextStyle(fontSize: TS.s, color: TG.rt, fontWeight: FontWeight.w600)),
                  Icon(Icons.chevron_right, size: 16, color: TG.rt),
                ]),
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
    // how many places really fit: one card for the whole trip before it starts, then per day while it is on
    if (a.dest != null && !a.dest!.done && a.tripMode) {
      items.add(TripFitCard(plan));
      if (nd < 2) items.add(DayFixCard(0, plan));
    }
    for (var i = 0; i < a.order.length; i++) {
      final o = a.order[i];
      if (a.isV(o.p)) continue;
      todo++;
      if (nd > 1 && a.dayF >= 0 && o.day != a.dayF) continue;
      if (nd > 1 && o.day != lastDay) {
        lastDay = o.day;
        shownDays.add(o.day);
        items.add(_dayHead(context, o.day));
        if (!a.dest!.done) items.add(DayFixCard(o.day, plan));
      }
      if (!a.passType(o.p)) continue; // filtered out by kind (Temple, Waterfall…)
      final l = a.tour != null && i < a.tour!.legs.length ? a.tour!.legs[i] : null;
      final rd = l != null && !l.straight;
      final sl = i < plan.length ? plan[i] : null;
      items.add(PlaceRow(
        num: '${i + 1}',
        color: nd > 1 ? hexColor(dayCol(o.day)) : TG.mk,
        title: o.p.n,
        sub: '',
        meta: placeMeta(o.p),
        photo: a.det[o.p.n]?.photos.firstOrNull,
        hint: sl != null ? '${slotText(sl)}${sl.warn.isNotEmpty ? ' · ${sl.warn}' : ''}' : 'Tap for photos, video & directions',
        hintIcon: sl != null ? (sl.bad ? Icons.warning_amber_rounded : Icons.schedule) : null,
        right1: a.distTxt(o.p),
        right2: '${rd ? '${l.km.toStringAsFixed(1)} km' : '≈ ${o.leg.toStringAsFixed(1)} km'} from ${i > 0 ? '#$i' : 'start'}${rd ? ' · ${fmt(l.min)}' : ''}',
        selected: i == a.selected,
        extra: nd > 1
            ? Align(
                alignment: Alignment.centerLeft,
                child: PopupMenuButton<int>(
                  tooltip: 'Move to another day',
                  initialValue: o.day,
                  onSelected: (v) => a.setDay(o.p, v),
                  itemBuilder: (_) => [
                    for (var d = 0; d < nd; d++) PopupMenuItem(value: d, child: Text('Day ${d + 1} · ${a.dayDate(d)}'))
                  ],
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      CircleAvatar(radius: 4, backgroundColor: hexColor(dayCol(o.day))),
                      gap(5),
                      Text('Day ${o.day + 1}', style: const TextStyle(fontSize: TS.s, fontWeight: FontWeight.w600)),
                      Icon(Icons.arrow_drop_down, size: 18, color: TG.mu),
                    ]),
                  ),
                ),
              )
            : null,
        trailing: IconButton(
          tooltip: 'Mark as visited',
          onPressed: () {
            HapticFeedback.lightImpact();
            a.markViewed(o.p);
          },
          icon: Icon(Icons.check_circle_outline, color: TG.mu),
        ),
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
      final d = a.dest;
      return EmptyState(
          icon: Icons.celebration_outlined,
          text: 'All chosen places are visited. Finish the trip to save it to History.',
          action: d != null && !d.draft && !d.done ? 'Finish trip' : null,
          onAction: d == null ? null : () => a.finishTrip(d));
    }
    return Column(children: items);
  }
}

class PlaceRow extends StatelessWidget {
  final String num, title, sub, hint, right1, right2;
  final Color color;
  final bool selected;
  final Widget? extra, trailing;
  final List<Widget> meta;

  /// A photo of the place (once its details were loaded), with the number on it.
  final String? photo;
  final IconData? hintIcon;
  final VoidCallback onTap;
  const PlaceRow(
      {super.key,
      required this.num,
      required this.color,
      required this.title,
      required this.sub,
      this.meta = const [],
      this.photo,
      this.hint = '',
      this.hintIcon,
      this.right1 = '',
      this.right2 = '',
      this.selected = false,
      this.extra,
      this.trailing,
      required this.onTap});
  @override
  Widget build(BuildContext context) {
    final badge = CircleAvatar(
        radius: photo != null ? 10 : 15,
        backgroundColor: color,
        child: Text(num, style: TextStyle(color: Colors.white, fontSize: photo != null ? TS.xs : TS.s, fontWeight: FontWeight.w700)));
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(6, 10, 0, 10),
        decoration: BoxDecoration(
            color: selected ? TG.soft : null,
            borderRadius: BorderRadius.circular(12),
            border: Border(bottom: BorderSide(color: TG.bd, width: .5))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (photo != null)
            SizedBox(
              width: 52,
              height: 52,
              child: Stack(clipBehavior: Clip.none, children: [
                ClipRRect(borderRadius: BorderRadius.circular(10), child: netImg(photo!, w: 52, h: 52)),
                Positioned(left: -4, top: -4, child: badge),
              ]),
            )
          else
            badge,
          gap(10),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: TS.body)),
            if (meta.isNotEmpty) ...[
              const SizedBox(height: 3),
              Wrap(spacing: 10, runSpacing: 2, children: meta),
            ],
            if (sub.isNotEmpty) mu(sub, size: TS.s),
            if (hint.isNotEmpty) ...[
              const SizedBox(height: 2),
              hintIcon != null ? iconText(hintIcon!, hint, size: TS.xs) : mu(hint, size: TS.xs),
            ],
            if (extra != null) extra!,
          ])),
          gap(6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 110),
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (right1.isNotEmpty) Text(right1, style: const TextStyle(fontSize: TS.s, fontWeight: FontWeight.w600)),
              if (right2.isNotEmpty) Text(right2, textAlign: TextAlign.right, style: TextStyle(fontSize: TS.xs, color: TG.mu)),
            ]),
          ),
          if (trailing != null) trailing! else gap(6),
        ]),
      ),
    );
  }
}

class VisitedList extends StatelessWidget {
  const VisitedList({super.key});
  @override
  Widget build(BuildContext context) {
    final a = app;
    final byKey = {for (final p in a.places) p.key: p};
    final ks = a.viewed.keys.where(a.inTrip).where((k) => byKey[k] == null || a.passType(byKey[k]!)).toList()
      ..sort((x, y) => a.viewed[y]!.t.compareTo(a.viewed[x]!.t));
    if (ks.isEmpty) {
      return EmptyState(
          icon: Icons.check_circle_outline,
          text: a.dest != null
              ? 'No places visited on this trip yet. Tap the check next to a place when you have been there.'
              : 'Search a destination to start a trip.');
    }
    return Column(children: [
      for (final k in ks)
        Builder(builder: (_) {
          final v = a.viewed[k]!;
          final ix = a.idxOf(k);
          return PlaceRow(
            num: ix >= 0 ? '${ix + 1}' : '•',
            color: TG.ok,
            title: v.n,
            sub: [v.d, if (v.t > 0) ftShort(v.t)].where((s) => s.isNotEmpty).join(' · '),
            hint: ix >= 0 ? 'Tap for details & directions' : 'Tap to show on map',
            trailing: IconButton(
              tooltip: 'Mark as not visited',
              onPressed: () => a.unvisit(k),
              icon: Icon(Icons.check_circle, color: TG.ok),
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
    if (a.dest == null || a.places.isEmpty) return const EmptyState(icon: Icons.travel_explore, text: 'Search a destination first.');
    final n = a.pickSel.length;
    final ps = [...a.places.where(a.passType)]..sort((x, y) => a.dkm(x).compareTo(a.dkm(y)));
    final some = a.typeF.isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 6, runSpacing: 6, children: [
        FilledButton.icon(onPressed: n == 0 ? null : a.applyPick, icon: const Icon(Icons.check, size: 18), label: Text('Show $n selected')),
        OutlinedButton(
            onPressed: () => setState(() => a.pickSel = {...a.pickSel, for (final p in ps) p.key: 1}),
            child: Text(some ? 'Select these ${ps.length}' : 'Select all')),
        OutlinedButton(
            onPressed: () => setState(() {
                  if (some) {
                    final shown = {for (final p in ps) p.key};
                    a.pickSel.removeWhere((k, _) => shown.contains(k));
                  } else {
                    a.pickSel = {};
                  }
                }),
            child: Text(some ? 'Clear these' : 'Clear')),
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
          subtitle: Text('${p.t}${a.isV(p) ? ' · visited' : ''}${LocalServices.i.needsPass(p, a.dest) ? ' · gate pass needed' : ''}', style: TextStyle(color: TG.mu, fontSize: TS.s)),
          secondary: Text(a.distTxt(p), style: const TextStyle(fontSize: TS.s)),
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
        Row(children: [
          Icon(Icons.place, color: TG.coral),
          gap(6),
          Expanded(
            child: Text(d.label.isNotEmpty ? d.label : d.name,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: TS.l), maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
        ]),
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

/// Icons for the route panel's travel modes ('bike' there is a motorbike / scooter).
IconData routeModeIcon(String m) => const {
      'car': Icons.directions_car,
      'train': Icons.train,
      'bus': Icons.directions_bus,
      'bike': Icons.two_wheeler,
    }[m] ??
    Icons.directions;


// ---------------- place kinds: Temple, Viewpoint, Museum, Waterfall… ----------------
/// Chips to show only some kinds of places (in the lists and on the map).
class TypeFilter extends StatelessWidget {
  const TypeFilter({super.key});
  @override
  Widget build(BuildContext context) {
    final a = app;
    if (a.dest == null || !a.tripMode) return const SizedBox.shrink();
    final kinds = PlaceTypes.present(a.tab == 'pick' ? a.places : a.active());
    if (kinds.length < 2) return const SizedBox.shrink();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: FilterChip(
            label: const Text('All kinds'),
            selected: a.typeF.isEmpty,
            showCheckmark: false,
            onSelected: (_) => a.clearTypes(),
          ),
        ),
        for (final (k, n) in kinds)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: FilterChip(
              label: Text('${k.emoji} ${k.label} · $n'),
              selected: a.typeF.contains(k.id),
              showCheckmark: false,
              onSelected: (_) => a.toggleType(k.id),
            ),
          ),
      ]),
    );
  }
}

// ---------------- a realistic day: how many places fit ----------------
/// Before the trip: "About 9 of 14 places fit in 2 days" — take the suggested ones, add a day, or keep all.
class TripFitCard extends StatelessWidget {
  final List<Slot?> plan;
  const TripFitCard(this.plan, {super.key});
  @override
  Widget build(BuildContext context) {
    final a = app;
    if (a.liveDay() >= 0) return const SizedBox.shrink(); // the trip is on: each day says it (DayFixCard)
    final nd = a.nDays();
    var n = 0;
    final extra = <Place>[], days = <int>[];
    for (var d = 0; d < nd; d++) {
      final f = a.dayFit(d, plan);
      n += f.left.length;
      if (f.extra.isEmpty || a.keptAll(d)) continue;
      extra.addAll(f.extra);
      days.add(d);
    }
    if (extra.isEmpty) return const SizedBox.shrink();
    final fit = n - extra.length;
    return _FitBox(
      icon: Icons.insights_outlined,
      title: 'Realistically about $fit of $n places fit in $nd day${nd > 1 ? 's' : ''}',
      text: 'Counting the drive between places and time at each (${DayPlan.clock(DayPlan.startMin)} – '
          '${DayPlan.clock(DayPlan.endMin)} each day), ${extra.length} would end after the day is over: '
          '${extra.take(4).map((p) => p.n).join(', ')}${extra.length > 4 ? '…' : ''}.',
      actions: [
        FilledButton(onPressed: () => a.dropPlaces(extra), child: Text('Take the $fit suggested')),
        if (nd < 14) OutlinedButton(onPressed: () => a.addDay(), child: const Text('Add a day')),
        TextButton(onPressed: () => a.keepAll(days), child: Text('Keep all $n')),
      ],
    );
  }
}

/// While the trip is on, for day [d]: places that won't fit before the day ends (move them on, remove some or
/// keep all), and a day that is over with places not covered (move them to the next day or remove them).
/// Updates every minute — the plan for today starts from now and from where you are.
class DayFixCard extends StatefulWidget {
  final int d;
  final List<Slot?> plan;
  const DayFixCard(this.d, this.plan, {super.key});
  @override
  State<DayFixCard> createState() => _DayFixCardState();
}

class _DayFixCardState extends State<DayFixCard> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && app.liveDay() == widget.d) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// The next day after [d] that is not over yet (-1: none — the trip needs one more day).
  int _next(int d) {
    final a = app;
    for (var k = d + 1; k < a.nDays(); k++) {
      if (!a.dayOver(k)) return k;
    }
    return -1;
  }

  @override
  Widget build(BuildContext context) {
    final a = app, d = widget.d;
    final live = a.liveDay();
    if (live < 0 || d < 0) return const SizedBox.shrink();
    final plan = d == live ? a.timePlan() : widget.plan; // today: from now, from where you are
    final f = a.dayFit(d, plan);
    if (f.left.isEmpty) return const SizedBox.shrink();
    final nx = _next(d);
    final nd = a.nDays();
    final label = d == live ? 'today' : 'Day ${d + 1}';
    String to(int k) => k == live ? 'today' : 'Day ${k + 1}';
    final canMove = nx >= 0 || nd < 14;
    void move(List<Place> ps) {
      if (nx >= 0) {
        a.moveToDay(ps, nx);
      } else {
        a.addDay(move: ps);
      }
    }

    if (a.dayOver(d)) {
      final n = f.left.length;
      return _FitBox(
        icon: Icons.event_busy_outlined,
        warn: true,
        title: '${d == live ? 'Today is over' : 'Day ${d + 1} is over'} — $n place${n > 1 ? 's' : ''} not covered',
        text: '${f.left.take(4).map((p) => p.n).join(', ')}${n > 4 ? '…' : ''}. Move them on, or remove the ones you will skip.',
        actions: [
          if (canMove)
            FilledButton(
                onPressed: () => move(f.left), child: Text(nx >= 0 ? 'Move ${n > 1 ? 'all ' : ''}to ${to(nx)}' : 'Add a day for them')),
          OutlinedButton(onPressed: () => showDayFix(context, d, f.left, f.left.toSet(), nx), child: const Text('Choose…')),
        ],
      );
    }
    if (f.extra.isEmpty || a.keptAll(d)) return const SizedBox.shrink();
    final fit = f.left.length - f.extra.length, k = f.extra.length;
    return _FitBox(
      icon: Icons.schedule_outlined,
      warn: true,
      title: 'Realistically $fit of ${f.left.length} place${f.left.length > 1 ? 's' : ''} fit $label',
      text: '${d == live ? 'From now and where you are, ' : ''}the day ends at ${DayPlan.clock(DayPlan.endMin)}: '
          '${f.extra.map((p) => p.n).take(3).join(', ')}${k > 3 ? '…' : ''} would be too late.',
      actions: [
        if (canMove) FilledButton(onPressed: () => move(f.extra), child: Text(nx >= 0 ? 'Move $k to ${to(nx)}' : 'Add a day for $k')),
        OutlinedButton(onPressed: () => a.dropPlaces(f.extra), child: Text('Remove $k')),
        TextButton(onPressed: () => a.keepAll([d]), child: const Text('Keep all')),
        TextButton(onPressed: () => showDayFix(context, d, f.left, f.extra.toSet(), nx), child: const Text('Choose…')),
      ],
    );
  }
}

class _FitBox extends StatelessWidget {
  final IconData icon;
  final String title, text;
  final List<Widget> actions;
  final bool warn;
  const _FitBox({required this.icon, required this.title, required this.text, required this.actions, this.warn = false});
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 6, bottom: 6),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
        decoration: BoxDecoration(
          color: (warn ? TG.warn : TG.rt).withValues(alpha: .08),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: (warn ? TG.warn : TG.rt).withValues(alpha: .35)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 20, color: warn ? TG.warn : TG.rt),
            gap(8),
            Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
          gap(4),
          mu(text, size: 12.5),
          gap(6),
          Wrap(spacing: 6, runSpacing: 2, children: actions),
        ]),
      );
}

/// Pick which of day [d]'s places to move to the next day (or a new day) or take out of the trip.
Future<void> showDayFix(BuildContext context, int d, List<Place> left, Set<Place> pre, int next) async {
  final a = app;
  final sel = {...pre};
  final nd = a.nDays();
  final r = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text('Day ${d + 1}: places not covered'),
        content: SizedBox(
          width: 420,
          child: ListView(shrinkWrap: true, children: [
            mu('Tick the places to move on or to remove.', size: 12.5),
            for (final p in left)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: sel.contains(p),
                title: Text(p.n, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('${PlaceTypes.byId(PlaceTypes.of(p)).emoji} ${p.t}', style: TextStyle(color: TG.mu, fontSize: TS.s)),
                onChanged: (v) => set(() => v == true ? sel.add(p) : sel.remove(p)),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(
              onPressed: sel.isEmpty ? null : () => Navigator.pop(ctx, 'drop'),
              child: Text('Remove ${sel.length}', style: TextStyle(color: TG.coral))),
          FilledButton(
              onPressed: sel.isEmpty || (next < 0 && nd >= 14) ? null : () => Navigator.pop(ctx, 'move'),
              child: Text(next >= 0 ? 'Move ${sel.length} to Day ${next + 1}' : 'Add a day for ${sel.length}')),
        ],
      ),
    ),
  );
  final ps = left.where(sel.contains).toList();
  if (r == 'drop') a.dropPlaces(ps);
  if (r == 'move') {
    if (next >= 0) {
      a.moveToDay(ps, next);
    } else {
      a.addDay(move: ps);
    }
  }
}
