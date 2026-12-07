import 'package:flutter/material.dart';

import '../core/util.dart';
import '../services/net.dart';
import 'common.dart';
import 'trip_tab.dart';
import 'trip_video_3d_sheet.dart';
import 'trip_video_sheet.dart';

class HistoryTab extends StatelessWidget {
  const HistoryTab({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final a = app;
        final l = a.live().where((t) => t.done).toList()
          ..sort((x, y) => (y.completedAt ?? 0).compareTo(x.completedAt ?? 0));
        var tp = 0;
        for (final t in l) {
          tp += t.visitedList.length;
        }
        return RefreshIndicator(
          onRefresh: () async {
            if (Net.online) a.sync();
            await Future.delayed(const Duration(milliseconds: 700));
            a.toast('Updated');
          },
          child: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 100), children: [
            ProfileCard(),
            const Text('History', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            if (l.isNotEmpty) mu('${l.length} trip${l.length > 1 ? 's' : ''} completed · $tp place${tp == 1 ? '' : 's'} covered'),
            gap(10),
            if (l.isEmpty)
              mu('No completed trips yet. On the map, tap “🏁 Finish trip” when you are done. Trips also finish automatically after their “to” date if you visited at least one place.'),
            for (final t in l)
              Builder(builder: (_) {
                final v = t.visitedList, c = t.chosen;
                final vs = {for (final x in v) x.key};
                final miss = c.where((p) => !vs.contains(p.key)).toList();
                return TgCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(t.titleText, style: const TextStyle(fontWeight: FontWeight.w700)),
                    gap(4),
                    mu('📅 ${t.range}\n✅ Completed ${ft(t.completedAt)}${t.auto ? ' (after the trip dates)' : ''}'
                        '\n📍 ${v.length} of ${c.length} places covered'
                        '${v.isNotEmpty ? ' · first ${ft(v.first.value.t)}${v.length > 1 ? ', last ${ft(v.last.value.t)}' : ''}' : ''}'
                        '${t.stats != null ? '\n🚗 Route through the places: ${t.stats!.km.toStringAsFixed(1)} km · ~${fmt(t.stats!.min)}' : ''}'
                        '${t.route != null && t.route!.km > 0 && t.from != null ? '\n🛣 ${t.from!.name} → ${t.name}: ${t.route!.km.toStringAsFixed(0)} km by road' : ''}',
                        size: 12.5),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text('Places covered (${v.length})${miss.isNotEmpty ? ' · not visited (${miss.length})' : ''}',
                          style: const TextStyle(fontSize: 14)),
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
                    Wrap(spacing: 8, runSpacing: 6, children: [
                      FilledButton(onPressed: () => a.openTrip(t), child: const Text('View on map')),
                      // every finished trip can be made into a video (1 free, then a subscription)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: TG.rt, foregroundColor: Colors.white),
                        onPressed: () {
                          a.openTrip(t);
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (context.mounted) openTripVideo(context);
                          });
                        },
                        icon: const Icon(Icons.movie_creation_outlined, size: 18),
                        label: const Text('Trip video'),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: TG.rt, foregroundColor: Colors.white),
                        onPressed: () {
                          a.openTrip(t);
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (context.mounted) openTripVideo3D(context);
                          });
                        },
                        icon: const Icon(Icons.view_in_ar, size: 18),
                        label: const Text('3D view'),
                      ),
                      OutlinedButton(onPressed: () => a.reopenTrip(t), child: const Text('↺ Reopen')),
                      OutlinedButton(onPressed: () => a.delTrip(t), child: const Text('Delete')),
                    ]),
                  ]),
                );
              }),
          ]),
        );
      });
}
