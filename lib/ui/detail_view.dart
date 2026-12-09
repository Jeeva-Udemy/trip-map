import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/backend.dart';
import '../services/details.dart';
import '../services/net.dart';
import 'common.dart';
import 'content_ui.dart';
import 'sheet_content.dart';

/// Place details: photos, description, entry fee, best time and how to get there.
class DetailView extends StatelessWidget {
  const DetailView({super.key});

  @override
  Widget build(BuildContext context) {
    final a = app;
    final i = a.detIdx;
    final o = a.order[i];
    final p = o.p;
    final tl = a.tour != null && i < a.tour!.legs.length ? a.tour!.legs[i] : null;
    final v = a.isV(p);
    final info = a.detInfo;
    final sub = '${a.nDays() > 1 ? 'Day ${o.day + 1} (${a.dayDate(o.day)}) · ' : ''}${p.t}'
        '${p.own == 'private' ? ' · 🔒 Private property' : ''} · ${a.distTxt(p)} · '
        '${tl != null && !tl.straight ? '${tl.km.toStringAsFixed(1)} km by road' : '${o.leg.toStringAsFixed(1)} km straight-line'} from ${i > 0 ? '#$i' : 'start'}';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton(onPressed: a.backFromDetail, child: const Text('← All places')),
        v
            ? OutlinedButton(
                onPressed: () {
                  a.backFromDetail();
                  a.unvisit(p.key);
                },
                child: const Text('↩ Mark as not viewed'))
            : FilledButton(onPressed: () => a.markViewed(p), child: const Text('✓ Mark as viewed')),
      ]),
      gap(10),
      Text('${i + 1}. ${p.n}', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
      mu(sub, size: 12.5),
      gap(8),
      _line(context, '🎟 ${p.fee.isNotEmpty ? 'Entry: ${p.fee}' : 'Entry fee not known yet'}', p.fee.isNotEmpty ? 'Update' : 'Add entry fee',
          () => reportFee(context, p)),
      _line(context, _timeText(p), p.season.isNotEmpty || p.tod.isNotEmpty ? 'Update' : 'Suggest best time', () => reportTime(context, p)),
      hoursLine(p, (parseYmd(a.dest?.dFrom) ?? DateTime.now()).add(Duration(days: a.nDays() > 1 ? o.day : 0))),
      PlaceReviews(p),
      gap(8),
      if (info == null)
        Row(children: [
          for (var k = 0; k < 2; k++)
            Container(
                margin: const EdgeInsets.only(right: 8),
                width: 150,
                height: 100,
                decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(10)))
        ])
      else if (info.photos.isNotEmpty)
        SizedBox(
          height: 130,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final u in info.photos.take(6))
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () => _photo(context, u),
                  child: ClipRRect(borderRadius: BorderRadius.circular(10), child: netImg(u, w: 180, h: 130)),
                ),
              )
          ]),
        ),
      gap(8),
      if (info == null)
        const Skel(1)
      else
        Text(
            info.text.isNotEmpty
                ? '${info.text}  (${info.credit.isNotEmpty ? info.credit : 'Wikipedia / Wikimedia Commons'})'
                : (info.photos.isNotEmpty
                    ? ''
                    : (Net.online ? 'No photos or description found for this place.' : 'Details were not saved for offline use.')),
            style: const TextStyle(fontSize: 13.5, height: 1.4)),
      if (info != null && info.text.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 8), child: AudioGuideButton(info.text)),
      if (info != null && Net.online) ...[
        for (final id in info.frames.take(2))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton(onPressed: () => openUrl(Backend.dvid(id)), child: const Text('▶ Play traveller video')),
          ),
        for (final u in info.videos.take(2))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton(onPressed: () => openUrl(u), child: const Text('▶ Play video (Wikimedia)')),
          ),
      ],
      gap(14),
      const Text('How to get there', style: TextStyle(fontWeight: FontWeight.w700)),
      gap(6),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final m in modes.keys)
          ChoiceChip(
            side: BorderSide(color: hexColor(modes[m]![2])),
            selected: a.detChosen == m,
            onSelected: (_) => a.pickMode(m),
            label: a.detRes[m] == null
                ? Row(mainAxisSize: MainAxisSize.min, children: [Text(modes[m]![0]), gap(4), spin(10)])
                : Text(a.detRes[m]!.err != null
                    ? '${modes[m]![0]} —'
                    : '${modes[m]![0]} ${a.detRes[m]!.label.isNotEmpty ? a.detRes[m]!.label : '${fmt(a.detRes[m]!.dur)} · ${a.detRes[m]!.dist.toStringAsFixed(1)} km'}'),
          )
      ]),
      gap(8),
      ..._chosen(context, i),
    ]);
  }

  String _timeText(Place p) {
    final has = p.season.isNotEmpty || p.tod.isNotEmpty;
    var t = has
        ? '🗓 Best time: ${[seasTxt(p.season), todTxt(p.tod)].where((s) => s.isNotEmpty).join(' · ')}${p.tip.isNotEmpty ? ' — ${p.tip}' : ''}'
        : '🗓 Best time to visit not known yet';
    final ts = tripSeason();
    if (p.season.isNotEmpty && !keysOf(p.season).contains(ts)) t += ' · ⚠ not at its best in ${sv(ts)!.n.toLowerCase()}';
    return t;
  }

  Widget _line(BuildContext context, String t, String btn, VoidCallback on) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(children: [
          Expanded(child: Text(t, style: const TextStyle(fontSize: 13))),
          TextButton(onPressed: on, child: Text(btn)),
        ]),
      );

  void _photo(BuildContext context, String u) {
    showDialog(
        context: context,
        builder: (_) => Dialog(
            insetPadding: const EdgeInsets.all(10),
            child: InteractiveViewer(child: netImg(u, fit: BoxFit.contain))));
  }

  List<Widget> _chosen(BuildContext context, int i) {
    final a = app;
    final all = modes.keys.every((m) => a.detRes[m] != null && a.detRes[m]!.err != null);
    if (all) {
      return [mu(Net.online ? 'No route found for this place.' : 'This route was not saved for offline use. Straight-line distance is shown above.')];
    }
    final m = a.detChosen;
    if (m == null) return [Row(children: [spin(), gap(8), mu('Finding routes…')])];
    final r = a.detRes[m]!;
    if (r.err != null) return [mu(r.err!)];
    final tr = m == 'train' || m == 'bus';
    final org = a.dest?.from?.name ?? 'your start';
    return [
      Text('${modes[m]![1]}: about ${fmt(r.dur)} · from ${tr ? org : (i > 0 ? a.order[i - 1].p.n : a.tour0.n)}',
          style: const TextStyle(fontWeight: FontWeight.w600)),
      if (r.flow.isNotEmpty) FlowList(r.flow),
      if (!tr)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: FilledButton(onPressed: a.startNavigation, child: const Text('🧭 Start navigation')),
        ),
      for (final row in r.rows)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Expanded(child: Text(row[0], style: const TextStyle(fontSize: 13))),
            mu(row[1], size: 12),
          ]),
        ),
      if (r.note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: mu(r.note, size: 12)),
    ];
  }
}

/// "Add entry fee" — sent to the admin (or saved with a private place).
Future<void> reportFee(BuildContext context, Place p) async {
  final fb = FeeVal();
  final ok = await uiModal(context,
      title: 'Entry fee for ${p.n}',
      msg: p.pid.isNotEmpty
          ? 'Saved with your private place.'
          : 'Tell us what it costs to get in. An admin checks it before everyone sees it.',
      body: FeeBox(fb),
      ok: p.pid.isNotEmpty ? 'Save' : 'Send',
      busy: 'Sending…', action: () async {
    final v = fb.val;
    if (v == null) return 'Enter the amount, or choose Free.';
    if (v.isEmpty) return 'Choose Free or Paid.';
    if (p.pid.isNotEmpty) {
      app.saveMyPlaces(app.myPlaces().map((m) {
        final x = asMap(m);
        if (x['id'] == p.pid) x['fee'] = v;
        return x;
      }).toList());
      p.fee = v;
      return null;
    }
    if (!Auth.signedIn) return 'Please sign in with Google first, so the admin knows who sent it.';
    await Auth.withTok();
    await Backend.api('submitFee', {
      'req': {'name': p.n, 'lat': p.a, 'lng': p.o, 'category': p.t, 'fee': v}
    });
    return null;
  });
  if (!ok) return;
  app.toast(p.pid.isNotEmpty ? 'Entry fee saved' : 'Thanks! The admin will check the entry fee.');
  app.loadMine();
  app.notify();
}

/// "Suggest best time" — season / time of day / tip.
Future<void> reportTime(BuildContext context, Place p) async {
  final f = TimeForm(p.season, p.tod, p.tip);
  final ok = await uiModal(context,
      title: 'Best time to visit ${p.n}',
      msg: p.pid.isNotEmpty ? 'Saved with your private place.' : 'When is it best to go? An admin checks it before everyone sees it.',
      body: f.widget(),
      ok: p.pid.isNotEmpty ? 'Save' : 'Send',
      busy: 'Sending…', action: () async {
    if (f.season.isEmpty && f.tod.isEmpty) return 'Choose at least one season or time of day.';
    if (p.pid.isNotEmpty) {
      app.saveMyPlaces(app.myPlaces().map((m) {
        final x = asMap(m);
        if (x['id'] == p.pid) {
          x['season'] = f.season;
          x['tod'] = f.tod;
          x['tip'] = f.tip.text.trim();
        }
        return x;
      }).toList());
      p.season = f.season;
      p.tod = f.tod;
      p.tip = f.tip.text.trim();
      return null;
    }
    if (!Auth.signedIn) return 'Please sign in with Google first, so the admin knows who sent it.';
    await Auth.withTok();
    await Backend.api('submitTime', {
      'req': {'name': p.n, 'lat': p.a, 'lng': p.o, 'category': p.t, 'season': f.season, 'tod': f.tod, 'tip': f.tip.text.trim()}
    });
    return null;
  });
  if (!ok) return;
  app.toast(p.pid.isNotEmpty ? 'Best time saved' : 'Thanks! The admin will check it.');
  app.loadMine();
  app.notify();
}
