import 'package:flutter/material.dart';

import '../core/util.dart';
import '../services/net.dart';
import 'app_select.dart';
import 'common.dart';
import '../core/models.dart';
import 'settings_sheet.dart';
import 'sheet_content.dart';
import 'trip_extras_ui.dart';
import 'trip_video_3d_sheet.dart';
import 'trip_video_sheet.dart';

class HistoryTab extends StatelessWidget {
  const HistoryTab({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: whenTab('hist'), // kept alive under the other tabs: redraws only while open
      builder: (context, _) {
        final a = app;
        final l = a.live().where((t) => t.done).toList()
          ..sort((x, y) => (y.completedAt ?? 0).compareTo(x.completedAt ?? 0));
        var tp = 0;
        for (final t in l) {
          tp += t.visitedList.length;
        }
        var km = 0.0;
        for (final t in l) {
          km += t.route != null && t.route!.km > 0 ? t.route!.km : (t.stats?.km ?? 0);
        }
        Widget stat(IconData ic, String v, String label) => Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
                decoration: BoxDecoration(color: TG.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: TG.bd)),
                child: Column(children: [
                  Icon(ic, color: TG.mk),
                  gap(4),
                  Text(v, style: const TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w800)),
                  mu(label, size: TS.s),
                ]),
              ),
            );
        return RefreshIndicator(
          onRefresh: () async {
            if (Net.online) a.sync();
            await Future.delayed(const Duration(milliseconds: 700));
            a.toast('Updated');
          },
          child: ListView(padding: const EdgeInsets.fromLTRB(14, 10, 14, 100), children: [
            Row(children: [
              Expanded(child: pageTitle('History')),
              ProfileButton(),
            ]),
            gap(8),
            if (l.isNotEmpty) ...[
              Row(children: [
                stat(Icons.flag_outlined, '${l.length}', l.length == 1 ? 'trip' : 'trips'),
                gap(8),
                stat(Icons.place_outlined, '$tp', tp == 1 ? 'place' : 'places'),
                gap(8),
                stat(Icons.route_outlined, km.toStringAsFixed(0), 'km by road'),
              ]),
              gap(12),
            ],
            if (l.isEmpty)
              EmptyState(
                  icon: Icons.history,
                  text: 'No completed trips yet. On the map, finish a trip when you are done — trips also finish by themselves '
                      'after their last date if you visited at least one place.',
                  action: 'Plan a trip',
                  onAction: () => a.go('trip')),
            for (final t in l)
              Builder(builder: (_) {
                final v = t.visitedList, c = t.chosen;
                final vs = {for (final x in v) x.key};
                final miss = c.where((p) => !vs.contains(p.key)).toList();
                // a photo of a visited place, when its details were loaded
                final cover = v
                    .map((x) => a.det[x.value.n]?.photos.firstOrNull)
                    .whereType<String>()
                    .firstOrNull;
                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(color: TG.card, borderRadius: BorderRadius.circular(16), border: Border.all(color: TG.bd)),
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: () => a.openTrip(t), // the whole card opens the trip on the map
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        if (cover != null && Net.online) netImg(cover, w: double.infinity, h: 120),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 12, 4, 0),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(t.titleText, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: TS.l)),
                                gap(4),
                                iconText(Icons.event_note_outlined, t.range),
                                iconText(Icons.check_circle_outline,
                                    'Completed ${ft(t.completedAt)}${t.auto ? ' (after the trip dates)' : ''}',
                                    color: TG.ok),
                                iconText(Icons.place_outlined, '${v.length} of ${c.length} places covered'),
                                if (t.route != null && t.route!.km > 0 && t.from != null)
                                  iconText(Icons.route_outlined, '${t.from!.name} → ${t.name}: ${t.route!.km.toStringAsFixed(0)} km by road')
                                else if (t.stats != null)
                                  iconText(Icons.route_outlined,
                                      'Through the places: ${t.stats!.km.toStringAsFixed(1)} km · ~${fmt(t.stats!.min)}'),
                              ]),
                            ),
                            PopupMenuButton<String>(
                              tooltip: 'More',
                              icon: const Icon(Icons.more_vert),
                              onSelected: (x) {
                                switch (x) {
                                  case 'map':
                                    a.openTrip(t);
                                  case 'reopen':
                                    a.reopenTrip(t);
                                  case 'budget':
                                    openBudget(context, t); // what was spent, and who owes whom
                                  case 'del':
                                    a.delTrip(t); // shows Undo
                                }
                              },
                              itemBuilder: (_) => [
                                menuItem('map', Icons.map_outlined, 'View on map'),
                                menuItem('reopen', Icons.undo, 'Reopen trip'),
                                menuItem('budget', Icons.savings_outlined, 'Budget'),
                                menuItem('del', Icons.delete_outline, 'Delete', color: TG.bad),
                              ],
                            ),
                          ]),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            shape: const Border(),
                            title: Text('Places covered (${v.length})${miss.isNotEmpty ? ' · not visited (${miss.length})' : ''}',
                                style: const TextStyle(fontSize: TS.body)),
                            expandedCrossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (v.isEmpty) mu('No places were marked as viewed.'),
                              for (var i = 0; i < v.length; i++)
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 2),
                                  child: Text('${i + 1}. ${v[i].value.n}${v[i].value.t > 0 ? '  ·  ${ft(v[i].value.t)}' : ''}'),
                                ),
                              if (miss.isNotEmpty) ...[gap(6), mu('Not visited'), for (final p in miss) Text('• ${p.n}')],
                              gap(6),
                            ],
                          ),
                        ),
                        // one main action: the trip video (Normal or 3D is chosen in the next step)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                          child: FilledButton.icon(
                            onPressed: () => _video(context, t),
                            icon: const Icon(Icons.movie_creation_outlined, size: 18),
                            label: const Text('Make trip video'),
                          ),
                        ),
                      ]),
                    ),
                  ),
                );
              }),
          ]),
        );
      });
}

/// Normal video or 3D street-view video? (same sign-in / free video / subscription rules for both)
Future<void> _video(BuildContext context, Trip t) async {
  final which = await showAppSheet<String>(
    useSafeArea: true,
    context: context,
    builder: (c) => Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        sheetHead(c, 'Make a trip video', icon: Icons.movie_creation_outlined),
        ListTile(
          leading: const Icon(Icons.movie_creation_outlined),
          title: const Text('Trip video'),
          subtitle: const Text('Your road on the map, with the places you visited'),
          onTap: () => Navigator.pop(c, 'video'),
        ),
        ListTile(
          leading: const Icon(Icons.view_in_ar),
          title: const Text('3D view'),
          subtitle: const Text('The same trip with street views at the places'),
          onTap: () => Navigator.pop(c, '3d'),
        ),
      ]),
    ),
  );
  if (which == null || !context.mounted) return;
  app.openTrip(t);
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted) return;
    if (which == '3d') {
      openTripVideo3D(context);
    } else {
      openTripVideo(context);
    }
  });
}
