import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../core/models.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/backend.dart';
import '../services/details.dart';
import '../services/net.dart';
import 'common.dart';
import 'content_ui.dart';
import 'google_ui.dart';
import 'services_ui.dart';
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
        '${p.own == 'private' ? ' · Private property' : ''} · ${a.distTxt(p)} · '
        '${tl != null && !tl.straight ? '${tl.km.toStringAsFixed(1)} km by road' : '${o.leg.toStringAsFixed(1)} km straight-line'} from ${i > 0 ? '#$i' : 'start'}';
    final vid = info == null || !Net.online
        ? null
        : (info.frames.isNotEmpty ? Backend.dvid(info.frames.first) : (info.videos.isNotEmpty ? info.videos.first : null));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      // header: back to the list + the place's name
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconButton(tooltip: 'All places', onPressed: a.backFromDetail, icon: const Icon(Icons.arrow_back)),
        gap(4),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${i + 1}. ${p.n}', style: const TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700)),
              mu(sub, size: TS.s),
            ]),
          ),
        ),
      ]),
      gap(10),
      // photos first, large
      if (info == null)
        Row(children: [
          for (var k = 0; k < 2; k++)
            Container(
                margin: const EdgeInsets.only(right: 8),
                width: 220,
                height: 160,
                decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(14)))
        ])
      else if (info.photos.isNotEmpty)
        SizedBox(
          height: 170,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final u in info.photos.take(6))
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () => _photo(context, u),
                  child: ClipRRect(borderRadius: BorderRadius.circular(14), child: netImg(u, w: 240, h: 170)),
                ),
              )
          ]),
        ),
      gap(12),
      // the actions, like Google Maps: one row of round buttons with labels
      Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
        _act(v ? Icons.check_circle : Icons.check_circle_outline, v ? 'Visited' : 'Mark visited', () {
          if (v) {
            a.backFromDetail();
            a.unvisit(p.key);
          } else {
            a.markViewed(p);
          }
        }, on: v),
        _act(Icons.navigation_outlined, 'Navigate', a.startNavigation),
        _act(Icons.ios_share, 'Share', () {
          SharePlus.instance.share(ShareParams(text: '${p.n}\nhttps://www.google.com/maps/search/?api=1&query=${p.a},${p.o}'));
        }),
        if (vid != null) _act(Icons.play_circle_outline, 'Video', () => openUrl(vid)),
      ]),
      gap(12),
      _line(context, Icons.confirmation_number_outlined,
          p.fee.isNotEmpty ? 'Entry: ${p.fee}' : 'Entry fee not known yet', p.fee.isNotEmpty ? 'Update' : 'Add entry fee',
          () => reportFee(context, p)),
      _line(context, Icons.event_available, _timeText(p), p.season.isNotEmpty || p.tod.isNotEmpty ? 'Update' : 'Suggest best time',
          () => reportTime(context, p)),
      hoursLine(p, (parseYmd(a.dest?.dFrom) ?? DateTime.now()).add(Duration(days: a.nDays() > 1 ? o.day : 0))),
      PlaceServices(p), // gate pass to book, guides, rentals
      PlaceReviews(p),
      GooglePlaceBox(p), // admins, while the Google map is on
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
            style: const TextStyle(fontSize: TS.body, height: 1.4)),
      if (info != null && info.text.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 8), child: AudioGuideButton(info.text)),
      if (info != null && Net.online) ...[
        for (final id in info.frames.skip(1).take(1))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton.icon(
                onPressed: () => openUrl(Backend.dvid(id)),
                icon: const Icon(Icons.play_circle_outline, size: 18),
                label: const Text('Another traveller video')),
          ),
        for (final u in info.videos.skip(info.frames.isEmpty ? 1 : 0).take(2))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton.icon(
                onPressed: () => openUrl(u),
                icon: const Icon(Icons.play_circle_outline, size: 18),
                label: const Text('Video (Wikimedia)')),
          ),
      ],
      gap(16),
      const Text('How to get there', style: TextStyle(fontWeight: FontWeight.w700, fontSize: TS.l)),
      gap(6),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final m in modes.keys)
          ChoiceChip(
            side: BorderSide(color: hexColor(modes[m]![2])),
            selected: a.detChosen == m,
            showCheckmark: false,
            avatar: Icon(modeIcon(m), size: 18),
            onSelected: (_) => a.pickMode(m),
            label: a.detRes[m] == null
                ? Row(mainAxisSize: MainAxisSize.min, children: [Text(modes[m]![1]), gap(4), spin(10)])
                : Text(a.detRes[m]!.err != null
                    ? '${modes[m]![1]} —'
                    : '${modes[m]![1]} ${a.detRes[m]!.label.isNotEmpty ? a.detRes[m]!.label : '${fmt(a.detRes[m]!.dur)} · ${a.detRes[m]!.dist.toStringAsFixed(1)} km'}'),
          )
      ]),
      gap(8),
      ..._chosen(context, i),
    ]);
  }

  /// A round action button with its label under it.
  Widget _act(IconData ic, String label, VoidCallback onTap, {bool on = false}) {
    final sel = on;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircleAvatar(
            radius: 22,
            backgroundColor: sel ? TG.ok : TG.rt.withValues(alpha: .12),
            child: Icon(ic, color: sel ? Colors.white : TG.rt),
          ),
          gap(4),
          Text(label, style: const TextStyle(fontSize: TS.s, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }

  String _timeText(Place p) {
    final has = p.season.isNotEmpty || p.tod.isNotEmpty;
    var t = has
        ? 'Best time: ${[seasTxt(p.season), todTxt(p.tod)].where((s) => s.isNotEmpty).join(' · ')}${p.tip.isNotEmpty ? ' — ${p.tip}' : ''}'
        : 'Best time to visit not known yet';
    final ts = tripSeason();
    if (p.season.isNotEmpty && !keysOf(p.season).contains(ts)) t += ' · not at its best in ${sv(ts)!.n.toLowerCase()}';
    return t;
  }

  Widget _line(BuildContext context, IconData ic, String t, String btn, VoidCallback on) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(children: [
          Icon(ic, size: 18, color: TG.mu),
          gap(8),
          Expanded(child: Text(t, style: const TextStyle(fontSize: TS.m))),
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
          child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: TG.rt),
              onPressed: a.startNavigation,
              icon: const Icon(Icons.navigation),
              label: const Text('Start navigation')),
        ),
      for (final row in r.rows)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Expanded(child: Text(row[0], style: const TextStyle(fontSize: TS.m))),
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
