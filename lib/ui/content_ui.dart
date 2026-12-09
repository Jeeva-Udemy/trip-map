import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/backend.dart';
import '../services/net.dart';
import '../services/opening_hours.dart';
import '../services/reviews.dart';
import '../services/templates.dart';
import '../services/voice.dart';
import 'common.dart';

// ---------------------------------------------------------------- ⭐ ratings & reviews in the place details
class PlaceReviews extends StatefulWidget {
  final Place p;
  const PlaceReviews(this.p, {super.key});
  @override
  State<PlaceReviews> createState() => _PlaceReviewsState();
}

class _PlaceReviewsState extends State<PlaceReviews> {
  (Rating?, List<Review>)? r;
  bool failed = false, all = false;
  String k = '';

  Future<void> _load() async {
    if (!Backend.on || !Net.online) {
      setState(() => failed = true);
      return;
    }
    try {
      final v = await Reviews.i.forPlace(widget.p);
      if (mounted) setState(() => r = v);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (k != widget.p.key) {
      k = widget.p.key;
      r = null;
      failed = false;
      Future.microtask(_load);
    }
    final v = r;
    final rt = v?.$1 ?? Reviews.i.of(widget.p);
    final l = v?.$2 ?? const <Review>[];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
            child: Text(
                rt != null ? '${_stars(rt.avg)}  ${rt.avg.toStringAsFixed(1)} · ${rt.count} review${rt.count == 1 ? '' : 's'}' : '☆ No reviews yet',
                style: const TextStyle(fontSize: TS.body, fontWeight: FontWeight.w600))),
        TextButton(onPressed: () => writeReview(context, widget.p, then: _load), child: const Text('Write a review')),
      ]),
      for (final x in (all ? l : l.take(3)))
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${_stars(x.stars.toDouble())}  ${x.name.isNotEmpty ? x.name : 'Traveller'} · ${dayMon(x.t)}', style: TextStyle(fontSize: TS.s, color: TG.mu)),
            if (x.text.isNotEmpty) Text(x.text, style: const TextStyle(fontSize: TS.m)),
          ]),
        ),
      if (l.length > 3) TextButton(onPressed: () => setState(() => all = !all), child: Text(all ? 'Show fewer' : 'All ${l.length} reviews')),
    ]);
  }
}

String _stars(double v) => List.generate(5, (i) => i < v.round() ? '★' : '☆').join();

Future<void> writeReview(BuildContext context, Place p, {VoidCallback? then}) async {
  if (!Auth.signedIn) {
    app.toast('Sign in with Google to write a review.');
    return;
  }
  var stars = 0;
  final txt = TextEditingController();
  try {
    final m = await Reviews.i.mine(p);
    if (m != null) {
      stars = toI(m['stars']);
      txt.text = toS(m['text']);
    }
  } catch (_) {}
  if (!context.mounted) return;
  final ok = await uiModal(context,
      title: 'Review ${p.n}',
      msg: 'An admin checks reviews before everyone sees them.',
      body: StatefulBuilder(
        builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            for (var i = 1; i <= 5; i++)
              IconButton(tooltip: '$i star${i > 1 ? 's' : ''}',
                  onPressed: () => set(() => stars = i),
                  icon: Icon(i <= stars ? Icons.star : Icons.star_border, color: const Color(0xFFF4B400), size: 32)),
          ]),
          TextField(controller: txt, maxLength: 300, maxLines: 3, decoration: const InputDecoration(hintText: 'One line about it (optional)')),
        ]),
      ),
      ok: 'Send',
      busy: 'Sending…', action: () async {
    if (stars < 1) return 'Tap the stars to rate it.';
    if (!Net.online) return 'Sending needs internet.';
    await Reviews.i.add(p, stars, txt.text);
    return null;
  });
  if (ok) {
    app.toast('Thanks! Your review will show once an admin checks it.');
    then?.call();
  }
}

/// "🕘 Today 9:00–17:00 · Closed on Mondays" for the place details (opening hours from OpenStreetMap).
Widget hoursLine(Place p, DateTime day) {
  final h = OpeningHours.i.of(p);
  if (h == null) return const SizedBox.shrink();
  const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final closed = [for (var k = 0; k < 7; k++) if (h.days[k] != null && h.days[k]!.isEmpty) wd[k]];
  final t = h.text(day);
  return Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
        'Open ${t.isNotEmpty ? '${wdDayMon(day).split(',').first}: $t' : 'Opening hours known'}${closed.isNotEmpty && closed.length < 7 ? ' · closed ${closed.join(', ')}' : ''}',
        style: TextStyle(fontSize: TS.m, color: h.closedOn(day) ? TG.bad : null)),
  );
}

// ---------------------------------------------------------------- 🔊 audio guide
class AudioGuideButton extends StatelessWidget {
  final String text;
  const AudioGuideButton(this.text, {super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Voice.i,
        builder: (_, __) => OutlinedButton.icon(
          onPressed: text.isEmpty ? null : () => Voice.i.read(text),
          icon: Icon(Voice.i.reading ? Icons.stop_circle_outlined : Icons.volume_up_outlined, size: 18),
          label: Text(Voice.i.reading ? 'Stop' : 'Listen'),
        ),
      );
}

// ---------------------------------------------------------------- 🏅 contributor points
class PointsChip extends StatefulWidget {
  const PointsChip({super.key});
  @override
  State<PointsChip> createState() => _PointsChipState();
}

class _PointsChipState extends State<PointsChip> {
  Map<String, dynamic>? p;

  @override
  void initState() {
    super.initState();
    Points.mine().then((v) {
      if (mounted) setState(() => p = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    final v = p;
    if (v == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: InkWell(
        onTap: () => openPoints(context, v),
        child: Text('${toS(v['badge'])} · ${toI(v['points'])} points', style: const TextStyle(fontSize: TS.s, fontWeight: FontWeight.w700)),
      ),
    );
  }
}

void openPoints(BuildContext context, Map<String, dynamic> v) {
  final next = asMap(v['next']);
  showModalBottomSheet(useSafeArea: true,
    context: context,
    backgroundColor: TG.card,
    isScrollControlled: true,
    builder: (_) => FractionallySizedBox(
      heightFactor: .75,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: ListView(children: [
          Text('${toS(v['badge'])} · ${toI(v['points'])} points', style: const TextStyle(fontSize: TS.xxl, fontWeight: FontWeight.w800)),
          if (next.isNotEmpty) mu('${toI(next['at']) - toI(v['points'])} more points to ${toS(next['badge'])}'),
          gap(10),
          mu('Points for what admins approve: a new place 10 · each photo / video 2 · entry fee 3 · best time 3 · review 2.', size: 12.5),
          gap(8),
          Text('📍 ${toI(v['places'])} places · 📷 ${toI(v['photos'])} photos · 🎟 ${toI(v['fees'])} fees · 🗓 ${toI(v['times'])} best times · ⭐ ${toI(v['reviews'])} reviews'),
          gap(16),
          const Text('Top contributors', style: TextStyle(fontWeight: FontWeight.w800)),
          gap(6),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: Points.leaders(),
            builder: (_, s) {
              if (s.connectionState != ConnectionState.done) return const Skel(3);
              final l = s.data ?? const [];
              if (l.isEmpty) return mu('No points yet — be the first!');
              return Column(children: [
                for (var i = 0; i < l.length; i++)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(radius: 14, child: Text('${i + 1}', style: const TextStyle(fontSize: TS.s))),
                    title: Text(toS(l[i]['who'])),
                    subtitle: Text(toS(l[i]['badge'])),
                    trailing: Text('${toI(l[i]['points'])}', style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
              ]);
            },
          ),
        ]),
      ),
    ),
  );
}

// ---------------------------------------------------------------- admin: reviews and ready-made trips
class ReviewsAdmin extends StatefulWidget {
  const ReviewsAdmin({super.key});
  @override
  State<ReviewsAdmin> createState() => _ReviewsAdminState();
}

class _ReviewsAdminState extends State<ReviewsAdmin> {
  String st = 'pending';
  Future<Map<String, dynamic>>? f;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    setState(() => f = Auth.withTok().then((_) => Backend.api('rvList', {'status': st})));
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 6, children: [
          for (final s in ['pending', 'approved', 'rejected'])
            ChoiceChip(
                label: Text(s[0].toUpperCase() + s.substring(1)),
                selected: st == s,
                onSelected: (_) {
                  st = s;
                  _load();
                }),
        ]),
        gap(8),
        FutureBuilder<Map<String, dynamic>>(
          future: f,
          builder: (_, s) {
            if (s.connectionState != ConnectionState.done) return const Skel(3);
            if (s.hasError) return mu(s.error is String ? s.error as String : 'Could not load the reviews.');
            final l = asList(s.data?['reviews']).map(asMap).toList();
            if (l.isEmpty) return mu('No $st reviews.');
            return Column(children: [
              for (final r in l)
                TgCard(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${_stars(toD(r['stars']))}  ${toS(r['name'])}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    mu('${toS(r['uname'])} · ${toS(r['email'])}', size: 12),
                    if (toS(r['text']).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(toS(r['text']))),
                    if (st == 'pending') ...[
                      gap(8),
                      Wrap(spacing: 8, children: [
                        FilledButton(onPressed: () => _decide(toS(r['id']), true), child: const Text('Approve')),
                        OutlinedButton(onPressed: () => _decide(toS(r['id']), false), child: const Text('Reject')),
                      ]),
                    ],
                  ]),
                ),
            ]);
          },
        ),
      ]);

  Future<void> _decide(String id, bool ok) async {
    try {
      await Auth.withTok();
      await Backend.api('rvReview', {'id': id, 'decision': ok ? 'approve' : 'reject'});
      app.toast(ok ? 'Review approved' : 'Review rejected');
    } catch (e) {
      app.toast(errMsg(e, 'Could not save.'));
    }
    _load();
  }
}

class TemplatesAdmin extends StatefulWidget {
  const TemplatesAdmin({super.key});
  @override
  State<TemplatesAdmin> createState() => _TemplatesAdminState();
}

class _TemplatesAdminState extends State<TemplatesAdmin> {
  Future<List<TripTemplate>>? f;

  @override
  void initState() {
    super.initState();
    f = Templates.list(force: true);
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        mu('To add one: open a trip on the map, choose its places and days, then tap the menu on the trip bar → “Save as a ready-made trip”.',
            size: 12.5),
        gap(8),
        FutureBuilder<List<TripTemplate>>(
          future: f,
          builder: (_, s) {
            if (s.connectionState != ConnectionState.done) return const Skel(3);
            final l = s.data ?? const [];
            if (l.isEmpty) return mu('No ready-made trips yet.');
            return Column(children: [
              for (final t in l)
                TgCard(
                  child: Row(children: [
                    Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(t.title, style: const TextStyle(fontWeight: FontWeight.w700)),
                      mu('${t.dest} · ${t.days} day${t.days > 1 ? 's' : ''} · ${t.places} places', size: 12),
                    ])),
                    IconButton(
                        tooltip: 'Remove',
                        onPressed: () async {
                          if (!await uiConfirm(context, 'Remove “${t.title}”?', 'It disappears from everyone\'s ready-made trips.', 'Remove',
                              danger: true)) {
                            return;
                          }
                          try {
                            await Templates.remove(t.id);
                          } catch (e) {
                            app.toast(errMsg(e, 'Could not remove it.'));
                          }
                          setState(() => f = Templates.list(force: true));
                        },
                        icon: Icon(Icons.delete_outline, color: TG.coral)),
                  ]),
                ),
            ]);
          },
        ),
      ]);
}
