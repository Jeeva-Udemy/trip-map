import 'package:flutter/material.dart';

import '../core/util.dart';
import '../services/auth.dart';
import '../services/backend.dart';
import '../services/geocode.dart';
import '../services/map_places.dart';
import '../services/net.dart';
import '../services/places.dart';
import '../services/video_access.dart';
import '../state/app_state.dart';
import 'common.dart';
import 'admin_add_place.dart';
import 'content_ui.dart';
import 'edit_place_page.dart';
import 'help_sheet.dart';
import 'place_media_page.dart';
import 'services_ui.dart';
import 'suggest_page.dart';
import 'settings_sheet.dart';

/// Admin: review suggestions, live places, the place database and support messages.
class AdminTab extends StatefulWidget {
  const AdminTab({super.key});
  @override
  State<AdminTab> createState() => _AdminTabState();
}

class _AdminTabState extends State<AdminTab> with SingleTickerProviderStateMixin {
  static const tabs = [
    ('pending', 'Pending', Icons.hourglass_empty),
    ('reviewed', 'Reviewed', Icons.fact_check_outlined), // approved and rejected, with filters
    ('places', 'Live places', Icons.place_outlined),
    ('svc', 'Rentals & guides', Icons.two_wheeler),
    ('db', 'Database', Icons.storage_outlined),
    ('support', 'Support', Icons.support_agent),
    ('video', 'Free videos', Icons.movie_creation_outlined),
    ('reviews', 'Reviews', Icons.star_outline),
    ('tpl', 'Ready-made trips', Icons.content_copy),
    ('cand', 'Place candidates', Icons.extension_outlined),
    ('crash', 'Crashes', Icons.bug_report_outlined),
  ];
  late final TabController tc = TabController(length: tabs.length, vsync: this);
  String st = 'pending';
  String supF = 'open';
  /// Reviewed tab filters: status (all / approved / rejected) and kind (all / tourist / building / fee / time).
  String revSt = 'all', revKind = 'all';
  /// Live places: tourist spots, or the shops / buildings on the map.
  bool bldList = false;
  Future<Map<String, dynamic>>? fut;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    tc.dispose();
    super.dispose();
  }

  void _load() {
    if (const {'svc', 'db', 'video', 'reviews', 'tpl', 'cand', 'crash'}.contains(st)) {
      setState(() => fut = null);
      return;
    }
    if (!Net.online || !Auth.tokValid()) {
      setState(() => fut = null);
      return;
    }
    setState(() => fut = st == 'reviewed'
        ? _reviewed()
        : st == 'support'
        ? Backend.api('supportList', {'status': supF})
        : st == 'places' && bldList
            ? Backend.api('mapPlaceList')
            : Backend.api('list', {'status': st}));
  }

  /// Approved and rejected requests together, newest decision first.
  Future<Map<String, dynamic>> _reviewed() async {
    final r = await Future.wait([Backend.api('list', {'status': 'approved'}), Backend.api('list', {'status': 'rejected'})]);
    int t(Map<String, dynamic> x) => DateTime.tryParse(toS(x['reviewedAt']))?.millisecondsSinceEpoch ?? 0;
    final l = [for (final j in r) ...asList(j['requests']).map(asMap)]..sort((a, b) => t(b).compareTo(t(a)));
    return {'ok': true, 'requests': l};
  }

  static String _kindOf(Map<String, dynamic> r) {
    final k = toS(r['kind']);
    return k == 'fee' || k == 'time' || k == 'building' ? k : 'place';
  }

  void showOnMap(String n, dynamic a, dynamic o) {
    app.go('map');
    app.pinPt = Pin(toD(a), toD(o), review: true, n: n);
    app.focusOn(toD(a), toD(o));
  }

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
        child: Row(children: [
          Expanded(child: pageTitle('Admin')),
          FilledButton.tonalIcon(
            onPressed: () => openAddPlace(context, onAdded: () {
              if (st == 'places') _load();
            }),
            icon: const Icon(Icons.add_location_alt_outlined, size: 20),
            label: const Text('Add place'),
          ),
          gap(6),
          ProfileButton(),
        ]),
      ),
      TabBar(
        controller: tc,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        labelColor: TG.mk,
        unselectedLabelColor: TG.mu,
        indicatorColor: TG.mk,
        dividerColor: TG.bd,
        onTap: (i) {
          st = tabs[i].$1;
          _load();
        },
        tabs: [for (final t in tabs) Tab(icon: Icon(t.$3, size: 20), text: t.$2, height: 56)],
      ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: () async => _load(),
          child: ListView(padding: const EdgeInsets.fromLTRB(14, 12, 14, 100), children: _body(context)),
        ),
      ),
    ]);
  }

  List<Widget> _body(BuildContext context) {
    if (!Net.online) return [mu('You are offline. Reviewing needs internet.')];
    if (!Auth.tokValid()) {
      return [
        mu('Your sign-in needs a refresh.'),
        gap(8),
        FilledButton(
            onPressed: () async {
              try {
                await Auth.withTok();
                _load();
              } catch (e) {
                app.toast('$e');
              }
            },
            child: const Text('Refresh sign-in')),
      ];
    }
    if (st == 'svc') return [const ServicesAdmin()];
    if (st == 'db') return [const DbAdmin()];
    if (st == 'video') return [const VideoFreeAdmin()];
    if (st == 'reviews') return [const ReviewsAdmin()];
    if (st == 'tpl') return [const TemplatesAdmin()];
    if (st == 'cand') return [const CandidatesAdmin()];
    if (st == 'crash') return [const CrashAdmin()];
    return [
      if (st == 'places')
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Wrap(spacing: 6, children: [
            for (final f in [(false, 'Tourist spots'), (true, 'Shops & buildings')])
              ChoiceChip(
                  label: Text(f.$2),
                  selected: bldList == f.$1,
                  onSelected: (_) {
                    bldList = f.$1;
                    _load();
                  }),
          ]),
        ),
      if (st == 'reviewed')
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 6, runSpacing: 4, children: [
              for (final f in [('all', 'All'), ('approved', 'Approved'), ('rejected', 'Rejected')])
                ChoiceChip(label: Text(f.$2), selected: revSt == f.$1, onSelected: (_) => setState(() => revSt = f.$1)),
            ]),
            gap(4),
            Wrap(spacing: 6, runSpacing: 4, children: [
              for (final f in [('all', 'All kinds'), ('place', 'Tourist spots'), ('building', 'Shops & buildings'), ('fee', 'Entry fees'), ('time', 'Best times')])
                ChoiceChip(label: Text(f.$2), selected: revKind == f.$1, onSelected: (_) => setState(() => revKind = f.$1)),
            ]),
          ]),
        ),
      if (st == 'support')
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Wrap(spacing: 6, children: [
            for (final f in [('open', 'Open'), ('resolved', 'Resolved'), ('all', 'All')])
              ChoiceChip(
                  label: Text(f.$2),
                  selected: supF == f.$1,
                  onSelected: (_) {
                    supF = f.$1;
                    _load();
                  }),
          ]),
        ),
      FutureBuilder<Map<String, dynamic>>(
        future: fut,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Skel(3);
          if (snap.hasError) return mu('${snap.error}');
          final j = snap.data ?? {};
          if (st == 'support') {
            final items = asList(j['items']).map(asMap).toList();
            if (items.isEmpty) return mu(supF == 'open' ? 'No open messages' : 'Nothing here yet.');
            return Column(children: [for (final r in items) _supCard(r)]);
          }
          var l = asList(st == 'places' ? j['places'] : j['requests']).map(asMap).toList();
          if (st == 'reviewed') {
            final all = l.length;
            l = l
                .where((r) => (revSt == 'all' || r['status'] == revSt) && (revKind == 'all' || _kindOf(r) == revKind))
                .toList();
            if (l.isEmpty) return mu(all == 0 ? 'Nothing reviewed yet.' : 'Nothing matches these filters.');
            final na = l.where((r) => r['status'] == 'approved').length;
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              mu('${l.length} shown · $na approved · ${l.length - na} rejected', size: 12),
              gap(8),
              for (final r in l) ReqCard(key: ValueKey(r['id']), r: r, st: toS(r['status']), onDone: _load, onMap: showOnMap),
            ]);
          }
          if (l.isEmpty) return mu(st == 'pending' ? 'No suggestions waiting for review' : 'Nothing here yet.');
          return Column(children: [
            for (final r in l)
              st == 'places'
                  ? (bldList ? _bldCard(r) : _placeCard(r))
                  : ReqCard(r: r, st: st, onDone: _load, onMap: showOnMap)
          ]);
        },
      ),
    ];
  }

  /// A shop / building on the map: where it is, who added it, hide / show.
  Widget _bldCard(Map<String, dynamic> p) {
    final on = p['active'] != false;
    final sub = [toS(p['category']), toS(p['address']), toS(p['phone'])].where((x) => x.isNotEmpty).join(' · ');
    return TgCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(toS(p['name']), style: const TextStyle(fontWeight: FontWeight.w700))),
          Badge2(on ? 'On the map' : 'Hidden', green: on),
        ]),
        if (sub.isNotEmpty) mu(sub, size: 12),
        mu('Added by ${toS(p['addedBy'])}${toS(p['approvedBy']).isNotEmpty && p['approvedBy'] != p['addedBy'] ? ' · approved by ${toS(p['approvedBy'])}' : ''} on ${ft(DateTime.tryParse(toS(p['created']))?.millisecondsSinceEpoch)}',
            size: 12),
        gap(6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(
              onPressed: () => showOnMap(toS(p['name']), p['lat'], p['lng']),
              icon: const Icon(Icons.map_outlined, size: 18),
              label: const Text('Show on map')),
          OutlinedButton(
              onPressed: () async {
                try {
                  await Backend.api('mapPlaceSetActive', {'id': p['id'], 'active': !on});
                  MapPlaces.i.refresh();
                  _load();
                } catch (e) {
                  app.toast('$e');
                }
              },
              child: Text(on ? 'Hide from everyone' : 'Show again')),
          FilledButton.tonalIcon(
              onPressed: () => openEditPlace(context, p, building: true, onSaved: _load),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Update')),
          OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: TG.bad),
              onPressed: () async {
                if (await deleteLivePlace(context, p, building: true)) _load();
              },
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('Delete')),
        ]),
      ]),
    );
  }

  Widget _placeCard(Map<String, dynamic> p) {
    final on = p['active'] == true || p['active'] == 'TRUE';
    return TgCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text('${toS(p['name'])} · ${toS(p['category'])}${p['ownership'] == 'private' ? ' · Private property' : ''}',
                  style: const TextStyle(fontWeight: FontWeight.w700))),
          Badge2(on ? 'Live' : 'Hidden', green: on),
        ]),
        mu('Suggested by ${toS(p['addedBy'])} · approved by ${toS(p['approvedBy'])} on ${ft(DateTime.tryParse(toS(p['approvedAt']))?.millisecondsSinceEpoch)}',
            size: 12),
        gap(6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(onPressed: () => showOnMap(toS(p['name']), p['lat'], p['lng']), icon: const Icon(Icons.map_outlined, size: 18), label: const Text('Show on map')),
          OutlinedButton.icon(
              onPressed: () => openPlaceMedia(context, toS(p['id']), toS(p['name']), onChanged: _load),
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
              label: Text('Photos & videos (${asList(p['media']).length})')),
          OutlinedButton(
              onPressed: () async {
                try {
                  await Backend.api('setActive', {'id': p['id'], 'active': !on});
                  Places.commT = 0;
                  Places.community(force: true);
                  MapPlaces.i.refresh(); // its name on the map at the next camera stop
                  _load();
                } catch (e) {
                  app.toast('$e');
                }
              },
              child: Text(on ? 'Hide from everyone' : 'Show again')),
          FilledButton.tonalIcon(
              onPressed: () => openEditPlace(context, p, building: false, onSaved: _load),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Update')),
          OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: TG.bad),
              onPressed: () async {
                if (await deleteLivePlace(context, p, building: false)) _load();
              },
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('Delete')),
        ]),
      ]),
    );
  }

  Widget _supCard(Map<String, dynamic> r) {
    final res = r['status'] == 'resolved';
    final rt = TextEditingController(text: toS(r['reply']));
    Future<void> upd(Map<String, dynamic> data, String msg) async {
      try {
        await Backend.api('supportUpdate', {'id': r['id'], ...data});
        app.toast(msg);
        _load();
      } catch (e) {
        app.toast('$e');
      }
    }

    final created = DateTime.tryParse(toS(r['created']))?.millisecondsSinceEpoch ?? toI(r['created']);
    return TgCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Badge2(hpTypeTxt(toS(r['type']))),
          gap(8),
          Expanded(child: mu('${toS(r['name']).isNotEmpty ? '${toS(r['name'])} · ' : ''}${toS(r['email'])} · ${ftShort(created)}', size: 12)),
          Badge2(res ? 'Resolved' : 'Open', green: res),
        ]),
        gap(6),
        Text(toS(r['message'])),
        for (final m in asList(r['media']).map(asMap))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: GestureDetector(
                onTap: () => openUrl(Backend.dview(toS(m['id']))),
                child: netImg(Backend.dimg(toS(m['id']), 400), h: 160)),
          ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Device and app details', style: TextStyle(fontSize: TS.m)),
          children: [
            Text('${toS(r['page']).isNotEmpty ? 'Where: ${toS(r['page'])}\n' : ''}${toS(r['device']).isNotEmpty ? toS(r['device']) : '(not shared)'}'
                '${toS(r['log']).isNotEmpty ? '\n\nRecent log:\n${toS(r['log'])}' : ''}',
                style: const TextStyle(fontFamily: 'monospace', fontSize: TS.s)),
          ],
        ),
        TextField(
            controller: rt,
            maxLines: 3,
            maxLength: 1500,
            decoration: const InputDecoration(labelText: 'Reply to the user (they see it in Help & Support)')),
        Wrap(spacing: 8, children: [
          FilledButton(
              onPressed: () {
                final t = rt.text.trim();
                if (t.isEmpty) {
                  app.toast('Write a reply first');
                  return;
                }
                upd({'reply': t, 'status': 'resolved'}, 'Reply sent');
              },
              child: Text(toS(r['reply']).isNotEmpty ? 'Update reply' : 'Send reply & resolve')),
          OutlinedButton(
              onPressed: () => upd({'status': res ? 'open' : 'resolved'}, res ? 'Reopened' : 'Marked as resolved'),
              child: Text(res ? 'Reopen' : 'Mark resolved')),
        ]),
      ]),
    );
  }
}

/// One suggestion / fee / best-time request.
class ReqCard extends StatefulWidget {
  final Map<String, dynamic> r;
  final String st;
  final VoidCallback onDone;
  final void Function(String, dynamic, dynamic) onMap;
  const ReqCard({super.key, required this.r, required this.st, required this.onDone, required this.onMap});
  @override
  State<ReqCard> createState() => _ReqCardState();
}

class _ReqCardState extends State<ReqCard> {
  late final nm = TextEditingController(text: toS(widget.r['name']));
  late final ds = TextEditingController(text: toS(widget.r['description']));
  late final fe = TextEditingController(text: toS(widget.r['fee']));
  // shops / buildings
  late final ad = TextEditingController(text: toS(widget.r['address']));
  late final ph = TextEditingController(text: toS(widget.r['phone']));
  late final wb = TextEditingController(text: toS(widget.r['website']));
  final nt = TextEditingController();
  late String cat = toS(widget.r['category']).isEmpty ? 'other' : toS(widget.r['category']);
  late String own = widget.r['ownership'] == 'private' ? 'private' : 'public';
  late final tf = TimeForm(toS(widget.r['season']), toS(widget.r['tod']), toS(widget.r['tip']));
  final drop = <String>[];
  String err = '';
  bool busy = false;

  Map<String, dynamic> get r => widget.r;

  Future<void> act(String dec) async {
    if (dec == 'approve' && nm.text.trim().isEmpty) {
      setState(() => err = 'Name is required.');
      return;
    }
    setState(() {
      busy = true;
      err = '';
    });
    try {
      await Backend.api('review', {
        'id': r['id'],
        'decision': dec,
        'name': nm.text.trim(),
        'category': cat,
        'description': ds.text.trim(),
        'note': nt.text.trim(),
        'fee': fe.text.trim(),
        'ownership': own,
        'season': tf.season,
        'tod': tf.tod,
        'tip': tf.tip.text.trim(),
        'address': ad.text.trim(),
        'phone': ph.text.trim(),
        'website': wb.text.trim(),
        'drop': drop,
      });
      Places.commT = 0;
      Places.community(force: true);
      MapPlaces.i.refresh(); // its name on the map at the next camera stop
      Places.fees.clear();
      app.toast(dec == 'approve'
          ? (r['kind'] == 'time'
              ? 'Best time saved for “${toS(r['name'])}”'
              : r['kind'] == 'building'
                  ? '“${toS(r['name'])}” is now on the map for everyone'
                  : '“${toS(r['name'])}” is now visible to everyone')
          : 'Suggestion rejected');
      widget.onDone();
    } catch (e) {
      setState(() {
        err = '$e';
        busy = false;
      });
    }
  }

  Widget _media(bool canDrop) {
    final m = asList(r['media']).map(asMap).toList();
    if (m.isEmpty) return mu('No photos or videos.');
    return SizedBox(
      height: 150,
      child: ListView(scrollDirection: Axis.horizontal, children: [
        for (final x in m)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Column(children: [
              Opacity(
                opacity: drop.contains(toS(x['id'])) ? .35 : 1,
                child: x['type'] == 'video'
                    ? OutlinedButton(onPressed: () => openUrl(Backend.dvid(toS(x['id']))), child: const Text('▶ Play video'))
                    : GestureDetector(
                        onTap: () => openUrl(Backend.dimg(toS(x['id']), 2000)),
                        child: ClipRRect(
                            borderRadius: BorderRadius.circular(8), child: netImg(Backend.dimg(toS(x['id']), 600), w: 150, h: 110))),
              ),
              if (canDrop)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Checkbox(
                      value: drop.contains(toS(x['id'])),
                      onChanged: (v) => setState(() {
                            if (v == true) {
                              drop.add(toS(x['id']));
                            } else {
                              drop.remove(toS(x['id']));
                            }
                          })),
                  const Text('don’t publish', style: TextStyle(fontSize: TS.s)),
                ]),
            ]),
          )
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pend = widget.st == 'pending';
    final kind = toS(r['kind']);
    final created = DateTime.tryParse(toS(r['created']))?.millisecondsSinceEpoch ?? toI(r['created']);
    final top = 'From ${toS(r['email'])} · ${ft(created)} · at ${toD(r['lat']).toStringAsFixed(5)}, ${toD(r['lng']).toStringAsFixed(5)}';
    final del = OutlinedButton(
        onPressed: () async {
          final ok = await uiModal(context,
              title: 'Delete this request?',
              msg: '“${toS(r['name'])}” from ${toS(r['email'])} will be removed for good. Its photos and videos move to the Drive bin.'
                  '${widget.st == 'approved' && kind != 'fee' ? '\n\nThe published place stays live — hide it under Live places if needed.' : ''}',
              ok: 'Delete',
              danger: true,
              busy: 'Deleting…', action: () async {
            await Backend.api('deleteReq', {'id': r['id']});
            return null;
          });
          if (ok) {
            app.toast('Request deleted');
            widget.onDone();
          }
        },
        child: const Text('Delete'));
    final mapB = OutlinedButton.icon(onPressed: () => widget.onMap(toS(r['name']), r['lat'], r['lng']), icon: const Icon(Icons.map_outlined, size: 18), label: const Text('Show on map'));
    if (!pend) {
      final reviewed = DateTime.tryParse(toS(r['reviewedAt']))?.millisecondsSinceEpoch ?? toI(r['reviewedAt']);
      return TgCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Badge2(widget.st == 'approved' ? 'Approved' : 'Rejected', green: widget.st == 'approved'),
            gap(8),
            Expanded(child: mu(top, size: 12)),
          ]),
          gap(6),
          _media(false),
          gap(6),
          Text(
              kind == 'time'
                  ? 'Best time · ${toS(r['name'])} · ${[seasTxt(toS(r['season'])), todTxt(toS(r['tod']))].where((s) => s.isNotEmpty).join(' · ')}${toS(r['tip']).isNotEmpty ? ' · ${toS(r['tip'])}' : ''}'
                  : kind == 'fee'
                      ? 'Entry fee · ${toS(r['name'])} · ${toS(r['fee'])}'
                      : kind == 'building'
                      ? 'Shop / building · ${toS(r['name'])} · ${toS(r['category'])}${toS(r['address']).isNotEmpty ? ' · ${toS(r['address'])}' : ''}'
                      : '${toS(r['name'])} · ${toS(r['category'])}${r['ownership'] == 'private' ? ' · Private property' : ''}${toS(r['fee']).isNotEmpty ? ' · Entry ${toS(r['fee'])}' : ''}',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          mu('${toS(r['description']).isNotEmpty ? '${toS(r['description'])} · ' : ''}${widget.st == 'approved' ? 'Approved' : 'Rejected'} by ${toS(r['reviewedBy'])} on ${ft(reviewed)}${toS(r['adminNote']).isNotEmpty ? ' · Note: ${toS(r['adminNote'])}' : ''}',
              size: 12),
          gap(6),
          Wrap(spacing: 8, runSpacing: 8, children: [
            mapB,
            // a published place: its photos and videos can be added (or removed) later
            if (widget.st == 'approved' && kind != 'fee' && kind != 'time' && kind != 'building' && toS(r['placeId']).isNotEmpty)
              FilledButton.tonalIcon(
                  onPressed: () => openPlaceMedia(context, toS(r['placeId']), toS(r['name'])),
                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                  label: const Text('Update photos & videos')),
            del,
          ]),
        ]),
      );
    }
    final bld = kind == 'building';
    final cl = bld ? bcats : cats;
    final catList = [...cl, if (!cl.contains(cat)) cat];
    return TgCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        mu(top, size: 12),
        if (kind == 'time') Text('Best time to visit ${toS(r['name'])}', style: const TextStyle(fontWeight: FontWeight.w700)),
        if (kind == 'fee') Text('Entry fee for ${toS(r['name'])}', style: const TextStyle(fontWeight: FontWeight.w700)),
        if (bld) const Text('Shop / building (shown on the map, not in trips)', style: TextStyle(fontWeight: FontWeight.w700)),
        gap(6),
        _media(true),
        if (kind != 'time' && kind != 'fee') ...[
          gap(8),
          TextField(controller: nm, decoration: const InputDecoration(labelText: 'Place name')),
          gap(8),
          DropdownButtonFormField<String>(
            initialValue: cat,
            decoration: const InputDecoration(labelText: 'Category'),
            items: [for (final c in catList) DropdownMenuItem(value: c, child: Text(c))],
            onChanged: (v) => setState(() => cat = v ?? 'other'),
          ),
          gap(8),
          TextField(controller: ds, maxLines: 3, decoration: const InputDecoration(labelText: 'Description')),
          if (bld) ...[
            gap(8),
            TextField(controller: ad, maxLines: 2, decoration: const InputDecoration(labelText: 'Address')),
            gap(8),
            TextField(controller: ph, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Phone')),
            gap(8),
            TextField(controller: wb, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Website')),
          ],
          if (!bld) ...[
          gap(8),
          DropdownButtonFormField<String>(
            initialValue: own,
            decoration: const InputDecoration(labelText: 'Property type'),
            items: const [
              DropdownMenuItem(value: 'public', child: Text('Public property')),
              DropdownMenuItem(value: 'private', child: Text('Private property')),
            ],
            onChanged: (v) => setState(() => own = v ?? 'public'),
          ),
          ],
        ],
        if (kind != 'fee' && !bld) ...[gap(10), mu('Best time to visit'), gap(4), tf.widget()],
        if (kind != 'time' && !bld) ...[
          gap(8),
          TextField(
              controller: fe,
              maxLength: 120,
              decoration: const InputDecoration(labelText: 'Entry fee', hintText: 'e.g. Free, or ₹20 · kids ₹10 (leave empty if unknown)')),
        ],
        TextField(
            controller: nt,
            decoration: const InputDecoration(labelText: 'Note to the traveller (optional)', hintText: 'e.g. Thanks! Added with a corrected name')),
        gap(8),
        if (busy)
          Row(children: [spin(), gap(8), const Text('Working…')])
        else
          Wrap(spacing: 8, runSpacing: 6, children: [
            FilledButton(
                onPressed: () => act('approve'),
                child: Text(kind == 'fee'
                    ? 'Approve fee'
                    : kind == 'time'
                        ? 'Approve best time'
                        : bld
                            ? 'Approve & add to map'
                            : 'Approve & publish')),
            OutlinedButton(
                onPressed: () async {
                  if (nt.text.trim().isNotEmpty) {
                    act('reject');
                    return;
                  }
                  if (await uiConfirm(context, 'Reject without a note?',
                      'The traveller will only see “Not added”. Add a note above to tell them why.', 'Reject',
                      danger: true)) {
                    act('reject');
                  }
                },
                child: const Text('Reject')),
            mapB,
            del,
          ]),
        if (err.isNotEmpty) Text(err, style: const TextStyle(color: TG.bad)),
      ]),
    );
  }
}

/// Database: add a whole area, search, hide/show places.
class DbAdmin extends StatefulWidget {
  const DbAdmin({super.key});
  @override
  State<DbAdmin> createState() => _DbAdminState();
}

class _DbAdminState extends State<DbAdmin> {
  final ar = TextEditingController(), q = TextEditingController();
  int rr = 20000;
  bool going = false;
  String stt = '';
  Map<String, String>? src;
  Future<Map<String, dynamic>>? list;
  String lq = '';

  @override
  void initState() {
    super.initState();
    _list('');
  }

  void _list(String s) => setState(() {
        lq = s;
        list = Backend.api('dbList', {'q': s});
      });

  Future<void> _go() async {
    final s = ar.text.trim();
    if (s.isEmpty) {
      setState(() => stt = 'Type a destination.');
      return;
    }
    setState(() {
      going = true;
      stt = '';
    });
    try {
      final d = await Geo.geocode(s, null, app.gpsPos);
      final r = await Places.livePlaces(d.lat, d.lng, rr, {}, (x, l) {
        if (mounted) {
          setState(() {
            src = Map.of(x);
            stt = l.isNotEmpty ? '${l.length} found so far' : '';
          });
        }
      }, []);
      setState(() {
        src = null;
        stt = 'Saving ${r.list.length} places…';
      });
      final j = await Backend.api('addPlaces', {
        'list': r.list.map((p) => {'n': p.n, 'a': p.a, 'o': p.o, 't': p.t, 's': p.src.isNotEmpty ? p.src : 'admin'}).toList()
      });
      final added = toI(j['added']);
      setState(() => stt =
          'Found ${r.list.length} places around ${d.name} — $added new added to the database${added < r.list.length ? ', ${r.list.length - added} were already there' : ''}.');
      _list('');
    } catch (e) {
      setState(() {
        src = null;
        stt = '$e';
      });
    } finally {
      if (mounted) setState(() => going = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    const srcl = {'osm': 'OpenStreetMap', 'tt': 'TomTom', 'wiki': 'Wikipedia', 'admin': 'Admin', 'search': 'Search'};
    return Column(children: [
      TgCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Add an area to our database', style: TextStyle(fontWeight: FontWeight.w700)),
          mu('Finds every tourist place around a destination (OpenStreetMap, TomTom, Wikipedia) and saves new ones. After this, searches there load instantly for everyone.',
              size: 12.5),
          gap(8),
          Row(children: [
            Expanded(child: TextField(controller: ar, decoration: const InputDecoration(hintText: 'e.g. Kodaikanal'))),
            gap(6),
            DropdownButton<int>(
                value: rr,
                items: const [
                  DropdownMenuItem(value: 10000, child: Text('10 km')),
                  DropdownMenuItem(value: 20000, child: Text('20 km')),
                  DropdownMenuItem(value: 40000, child: Text('40 km')),
                ],
                onChanged: (v) => setState(() => rr = v ?? 20000)),
            gap(6),
            FilledButton(onPressed: going ? null : _go, child: going ? spin(16) : const Text('Find & save')),
          ]),
          if (src != null) ...[gap(6), SrcChips(src!)],
          if (stt.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: mu(stt, size: 12.5)),
        ]),
      ),
      TgCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
                child: TextField(
                    controller: q,
                    decoration: const InputDecoration(hintText: 'Search places in the database'),
                    onSubmitted: (v) => _list(v.trim()))),
            gap(6),
            OutlinedButton(onPressed: () => _list(q.text.trim()), child: const Text('Search')),
          ]),
          gap(8),
          FutureBuilder<Map<String, dynamic>>(
            future: list,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) return const Skel(3);
              if (snap.hasError) return mu('${snap.error}');
              final j = snap.data ?? {};
              final ps = asList(j['places']).map(asMap).toList();
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                mu('${toI(j['total'])} places in the database${lq.isNotEmpty ? ' · ${toI(j['matches'])} match “$lq”' : ''}${toI(j['matches']) > 200 ? ' (showing the newest 200)' : ''}',
                    size: 12),
                if (ps.isEmpty)
                  mu(lq.isNotEmpty ? 'No match.' : 'Empty so far — it fills up as people search, or use “Add an area” above.'),
                for (final p in ps)
                  StatefulBuilder(
                    builder: (context, set) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(toS(p['name']), style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(
                          '${toS(p['region']).isNotEmpty ? '${toS(p['region'])} · ' : ''}${toS(p['category']).isEmpty ? 'place' : toS(p['category'])} · from ${srcl[toS(p['source'])] ?? toS(p['source'])}${p['active'] == true ? '' : ' · hidden'}${p['bad'] == true ? ' · ⚠ no valid lat/lng' : ''}',
                          style: TextStyle(fontSize: TS.s, color: TG.mu)),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                            tooltip: 'Show on map',
                            onPressed: () {
                              app.go('map');
                              app.pinPt = Pin(toD(p['lat']), toD(p['lng']), review: true, n: toS(p['name']));
                              app.focusOn(toD(p['lat']), toD(p['lng']));
                            },
                            icon: const Icon(Icons.map_outlined)),
                        TextButton(
                            onPressed: () async {
                              try {
                                await Backend.api('dbSetActive', {'id': p['id'], 'active': p['active'] != true});
                                set(() => p['active'] = p['active'] != true);
                              } catch (e) {
                                app.toast('$e');
                              }
                            },
                            child: Text(p['active'] == true ? 'Hide' : 'Show')),
                      ]),
                    ),
                  ),
              ]);
            },
          ),
        ]),
      ),
    ]);
  }
}

/// Admin: people who can make trip videos for free (no subscription needed).
class VideoFreeAdmin extends StatefulWidget {
  const VideoFreeAdmin({super.key});
  @override
  State<VideoFreeAdmin> createState() => _VideoFreeAdminState();
}

class _VideoFreeAdminState extends State<VideoFreeAdmin> {
  final em = TextEditingController(), note = TextEditingController();
  Future<List<Map<String, dynamic>>>? list;
  bool busy = false;
  String stt = '';

  @override
  void initState() {
    super.initState();
    _list();
  }

  @override
  void dispose() {
    em.dispose();
    note.dispose();
    super.dispose();
  }

  void _list() => setState(() => list = VideoAccess.freeList());

  Future<void> _set(String email, bool on) async {
    setState(() {
      busy = true;
      stt = '';
    });
    try {
      await VideoAccess.setFree(email, on, note: on ? note.text.trim() : '');
      if (on) {
        em.clear();
        note.clear();
      }
      stt = on ? '$email can now make trip videos for free.' : '$email no longer has free video access.';
      _list();
    } catch (e) {
      stt = '$e';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TgCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Give free trip videos', style: TextStyle(fontWeight: FontWeight.w700)),
          mu('These Google accounts can make unlimited trip videos without a subscription. Admins always can.', size: 12.5),
          gap(8),
          TextField(
              controller: em,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(hintText: 'Gmail address, e.g. friend@gmail.com')),
          gap(6),
          TextField(controller: note, decoration: const InputDecoration(hintText: 'Note (optional), e.g. travel blogger')),
          gap(8),
          FilledButton(
              onPressed: busy
                  ? null
                  : () {
                      final e = em.text.trim();
                      if (e.isEmpty) {
                        setState(() => stt = 'Type a Gmail address.');
                        return;
                      }
                      _set(e, true);
                    },
              child: busy ? spin(16) : const Text('Give free access')),
          if (stt.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: mu(stt)),
        ]),
      ),
      gap(10),
      FutureBuilder<List<Map<String, dynamic>>>(
        future: list,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Skel(2);
          if (snap.hasError) return mu('${snap.error}');
          final l = snap.data ?? [];
          if (l.isEmpty) return mu('Nobody has free video access yet.');
          return Column(children: [
            for (final r in l)
              TgCard(
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(toS(r['email']), style: const TextStyle(fontWeight: FontWeight.w600)),
                      if (toS(r['note']).isNotEmpty) mu(toS(r['note']), size: 12.5),
                      mu('${toI(r['videos'])} video${toI(r['videos']) == 1 ? '' : 's'} made'
                          '${toS(r['compBy']).isNotEmpty ? ' · added by ${toS(r['compBy'])}' : ''}',
                          size: 12),
                    ]),
                  ),
                  TextButton(
                      onPressed: busy
                          ? null
                          : () async {
                              if (await uiConfirm(context, 'Remove free access?',
                                  '${toS(r['email'])} will need the free video or a subscription to make trip videos.', 'Remove',
                                  danger: true)) {
                                _set(toS(r['email']), false);
                              }
                            },
                      child: const Text('Remove')),
                ]),
              ),
          ]);
        },
      ),
    ]);
  }
}

/// Places sent by the app wait here until an admin approves them (or 3 different people sent the same place).
class CandidatesAdmin extends StatefulWidget {
  const CandidatesAdmin({super.key});
  @override
  State<CandidatesAdmin> createState() => _CandidatesAdminState();
}

class _CandidatesAdminState extends State<CandidatesAdmin> {
  Future<Map<String, dynamic>>? fut;
  final done = <String>{};

  @override
  void initState() {
    super.initState();
    fut = Backend.api('candList');
  }

  Future<void> _decide(String key, bool ok) async {
    try {
      await Backend.api('candReview', {'key': key, 'decision': ok ? 'approve' : 'reject'});
      setState(() => done.add(key));
      app.toast(ok ? 'Added to the place database' : 'Rejected');
    } catch (e) {
      app.toast(errMsg(e, 'Could not save. Try again.'));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
        future: fut,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Skel(3);
          if (snap.hasError) return mu(errMsg(snap.error, 'Could not load the candidates.'));
          final l = asList(snap.data?['items']).map(asMap).where((r) => !done.contains(toS(r['key']))).toList();
          if (l.isEmpty) return mu('No places waiting');
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            mu('Places people sent from search results. 3 different people sending the same place adds it automatically.', size: 12.5),
            gap(8),
            for (final r in l)
              TgCard(
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(toS(r['name']), style: const TextStyle(fontWeight: FontWeight.w600)),
                      mu('${toS(r['category'])} · sent by ${toI(r['users'])} '
                          '${toI(r['users']) == 1 ? 'person' : 'people'} · ${toD(r['lat']).toStringAsFixed(4)}, ${toD(r['lng']).toStringAsFixed(4)}',
                          size: 12),
                    ]),
                  ),
                  IconButton(
                      tooltip: 'Show on map',
                      icon: const Icon(Icons.map_outlined),
                      onPressed: () {
                        app.go('map');
                        app.pinPt = Pin(toD(r['lat']), toD(r['lng']), review: true, n: toS(r['name']));
                        app.focusOn(toD(r['lat']), toD(r['lng']));
                      }),
                  IconButton(tooltip: 'Approve', icon: Icon(Icons.check, color: TG.ok), onPressed: () => _decide(toS(r['key']), true)),
                  IconButton(tooltip: 'Reject', icon: Icon(Icons.close, color: TG.coral), onPressed: () => _decide(toS(r['key']), false)),
                ]),
              ),
          ]);
        },
      );
}

/// Crashes and errors the app reported, with the log lines from just before.
class CrashAdmin extends StatefulWidget {
  const CrashAdmin({super.key});
  @override
  State<CrashAdmin> createState() => _CrashAdminState();
}

class _CrashAdminState extends State<CrashAdmin> {
  Future<Map<String, dynamic>>? fut;

  @override
  void initState() {
    super.initState();
    fut = Backend.api('crashList', {'limit': 50});
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
        future: fut,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Skel(3);
          if (snap.hasError) return mu(errMsg(snap.error, 'Could not load the crash reports.'));
          final l = asList(snap.data?['items']).map(asMap).toList();
          if (l.isEmpty) return mu('No crash reports');
          return Column(children: [
            for (final r in l)
              TgCard(
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(toS(r['error']).split('\n').first, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: TS.body, fontWeight: FontWeight.w600)),
                  subtitle: mu('${toS(r['created']).replaceFirst('T', ' ').split('.').first} · v${toS(r['appVer'])}'
                      '${toS(r['email']).isNotEmpty ? ' · ${toS(r['email'])}' : ''}', size: 12),
                  children: [
                    SelectableText('${toS(r['device'])}\n\n${toS(r['stack'])}\n\n${toS(r['log'])}',
                        style: const TextStyle(fontSize: TS.xs, fontFamily: 'monospace')),
                  ],
                ),
              ),
          ]);
        },
      );
}
