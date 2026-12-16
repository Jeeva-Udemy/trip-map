import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart';
import '../core/validate.dart';
import '../services/auth.dart';
import '../services/geocode.dart';
import '../services/local_services.dart';
import 'ac_field.dart';
import 'common.dart';
import 'map_picker.dart';

// Rentals, guides and gate passes: what the traveller sees, and the admin's form.

const _kinds = [
  ('rental', 'Bike / car rental', 'Rentals', Icons.two_wheeler),
  ('guide', 'Guide', 'Guides', Icons.hiking),
  ('pass', 'Gate pass / booking', 'Gate passes', Icons.confirmation_number_outlined),
];

IconData _kindIcon(String k) => _kinds.firstWhere((x) => x.$1 == k, orElse: () => _kinds.first).$4;

const _vehicles = [
  ('scooter', 'Scooter', Icons.electric_scooter),
  ('bike', 'Bike', Icons.two_wheeler),
  ('car', 'Car (self-drive)', Icons.directions_car_outlined),
  ('cab', 'Car with driver', Icons.local_taxi_outlined),
  ('jeep', 'Jeep', Icons.airport_shuttle_outlined),
  ('van', 'Van / tempo', Icons.airport_shuttle_outlined),
  ('auto', 'Auto', Icons.electric_rickshaw_outlined),
  ('cycle', 'Bicycle', Icons.directions_bike),
];

(String, String, IconData) _vehicle(String t) => _vehicles.firstWhere((x) => x.$1 == t, orElse: () => _vehicles[2]);

/// "400" → "₹400"; anything else as the admin wrote it.
String _rent(String r) => RegExp(r'^\d+$').hasMatch(r) ? '₹$r' : r;

/// "Book at least 3 days ahead — by Fri, 8 Jan" / "Book before you go".
String passWhen(LocalSvc s, Trip? t) {
  if (s.daysBefore <= 0) return 'Book before you go';
  final n = 'Book at least ${s.daysBefore} day${s.daysBefore > 1 ? 's' : ''} ahead';
  final by = t == null ? null : s.bookBy(t.dFrom);
  if (by == null) return n;
  return ymd(by).compareTo(today()) < 0 ? '$n — do it now' : '$n — by ${wdDayMon(by)}';
}

// ---------------------------------------------------------------- traveller: one entry
class SvcCard extends StatelessWidget {
  final LocalSvc s;

  /// The trip it is shown for (gate passes: "I have booked this").
  final Trip? trip;

  /// The trip's places a pass is for.
  final List<String> at;

  /// Measure the distance from here.
  final LL? from;
  final String fromName;
  const SvcCard(this.s, {super.key, this.trip, this.at = const [], this.from, this.fromName = ''});

  @override
  Widget build(BuildContext context) {
    final t = trip, f = from;
    final open = s.openAt(DateTime.now());
    final km = f == null ? null : hav(f.a, f.o, s.lat, s.lng);
    final booked = t != null && t.booked.contains(s.id);
    Widget line(IconData ic, String x, {Color? color}) => Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(ic, size: 16, color: color ?? TG.mu),
            gap(8),
            Expanded(child: Text(x, style: TextStyle(fontSize: TS.m, color: color))),
          ]),
        );
    return TgCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(_kindIcon(s.kind), color: s.isPass ? TG.warn : TG.mk),
          gap(10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: TS.l)),
              mu(
                  [
                    if (s.area.isNotEmpty) s.area,
                    if (!s.isPass && km != null) '${km.toStringAsFixed(1)} km from $fromName',
                  ].join(' · '),
                  size: TS.s),
            ]),
          ),
          if (booked) const Badge2('Booked', green: true) else if (open != null) Badge2(open ? 'Open now' : 'Closed now', green: open),
        ]),
        if (s.isPass) ...[
          if (at.isNotEmpty) line(Icons.place_outlined, 'Needed for: ${at.join(', ')}'),
          if (!booked) line(Icons.event_available, passWhen(s, t), color: TG.warn),
        ],
        if (s.address.isNotEmpty) line(Icons.location_on_outlined, s.address),
        if (s.hoursText.isNotEmpty) line(Icons.schedule, s.hoursText),
        if (s.phone.isNotEmpty) line(Icons.call_outlined, s.phones.join(', ')),
        if (s.covers.isNotEmpty) line(Icons.terrain_outlined, s.covers),
        if (s.price.isNotEmpty) line(Icons.currency_rupee, s.price),
        if (s.docs.isNotEmpty) line(Icons.badge_outlined, 'Carry: ${s.docs}'),
        if (s.note.isNotEmpty) line(Icons.info_outline, s.note),
        if (s.vehicles.isNotEmpty) ...[
          gap(8),
          for (final v in s.vehicles)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Icon(_vehicle(toS(v['t'])).$3, size: 18, color: TG.mk),
                gap(8),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(toS(v['n']).isEmpty ? _vehicle(toS(v['t'])).$2 : '${_vehicle(toS(v['t'])).$2} · ${toS(v['n'])}',
                        style: const TextStyle(fontSize: TS.m)),
                    if (toS(v['g']).isNotEmpty) mu(toS(v['g']), size: TS.s),
                  ]),
                ),
                if (toS(v['r']).isNotEmpty) Text(_rent(toS(v['r'])), style: const TextStyle(fontSize: TS.m, fontWeight: FontWeight.w700)),
              ]),
            ),
        ],
        gap(8),
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (s.isPass && s.link.isNotEmpty)
            FilledButton.icon(
                onPressed: () => openUrl(s.link), icon: const Icon(Icons.open_in_new, size: 18), label: const Text('Book online')),
          for (final p in s.phones)
            OutlinedButton.icon(
                onPressed: () => openUrl(LocalSvc.telUrl(p)),
                icon: const Icon(Icons.call, size: 18),
                label: Text(s.phones.length > 1 ? p : 'Call')),
          if (s.whatsapp.isNotEmpty)
            OutlinedButton.icon(
                onPressed: () => openUrl(LocalSvc.waUrl(s.whatsapp)),
                icon: const Icon(Icons.chat_outlined, size: 18),
                label: const Text('WhatsApp')),
          if (!s.isPass)
            OutlinedButton.icon(
                onPressed: () => openUrl('https://www.google.com/maps/dir/?api=1&destination=${s.lat},${s.lng}'),
                icon: const Icon(Icons.directions_outlined, size: 18),
                label: const Text('Directions')),
          if (!s.isPass && s.link.isNotEmpty)
            OutlinedButton.icon(
                onPressed: () => openUrl(s.link), icon: const Icon(Icons.open_in_new, size: 18), label: const Text('Website')),
        ]),
        if (s.isPass && t != null && !t.done)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            value: booked,
            title: const Text('I have booked this'),
            onChanged: (v) {
              t.booked.remove(s.id);
              if (v == true) t.booked.add(s.id);
              app.saveTrip(t);
              app.notify(); // a trip that isn't saved yet
            },
          ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- traveller: the list
/// Everything for trip [t] (or for one place [p]), starting on the tab [kind].
void openServices(BuildContext context, {Trip? t, Place? p, String kind = 'rental'}) {
  showAppSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => FractionallySizedBox(heightFactor: .85, child: _ServicesSheet(t, p, kind)));
}

class _ServicesSheet extends StatefulWidget {
  final Trip? t;
  final Place? p;
  final String kind;
  const _ServicesSheet(this.t, this.p, this.kind);
  @override
  State<_ServicesSheet> createState() => _ServicesSheetState();
}

class _ServicesSheetState extends State<_ServicesSheet> {
  late String kind = widget.kind;

  List<PassNeed> _of(String k) {
    final p = widget.p, t = widget.t;
    final sv = LocalServices.i;
    if (p != null) return [for (final s in sv.forPlace(p, kind: k)) PassNeed(s, [p.n])];
    if (t == null) return const [];
    return k == 'pass' ? sv.passesFor(t) : [for (final s in sv.forTrip(t, k)) PassNeed(s, const [])];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app, // "I have booked this" redraws the list
        builder: (context, _) {
          final p = widget.p, t = widget.t;
          final name = p?.n ?? t?.name ?? '';
          final from = p != null ? p.ll : (t != null ? LL(t.lat, t.lng) : null);
          final lists = {for (final k in _kinds) k.$1: _of(k.$1)};
          final l = lists[kind] ?? const <PassNeed>[];
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            sheetHead(context, name, icon: _kindIcon(kind)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                for (final k in _kinds)
                  ChoiceChip(
                    avatar: Icon(k.$4, size: 18),
                    showCheckmark: false,
                    label: Text('${k.$3} (${lists[k.$1]!.length})'),
                    selected: kind == k.$1,
                    onSelected: (_) => setState(() => kind = k.$1),
                  ),
              ]),
            ),
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), children: [
                if (l.isEmpty)
                  EmptyState(
                      icon: _kindIcon(kind),
                      text: kind == 'pass' ? 'No gate pass is listed for $name.' : 'None added for $name yet.'),
                for (final x in l) SvcCard(x.s, trip: t, at: x.at, from: from, fromName: name),
                if (l.isNotEmpty) mu('Added by the app\'s admin. Please confirm prices and timings before you pay.', size: TS.s),
              ]),
            ),
          ]);
        },
      );
}

// ---------------------------------------------------------------- traveller: on the trip panel and in the place details
/// On the trip: passes still to book (orange), and how many rentals and guides there are.
class TripServices extends StatelessWidget {
  final Trip t;
  const TripServices(this.t, {super.key});
  @override
  Widget build(BuildContext context) {
    if (t.done) return const SizedBox.shrink();
    final sv = LocalServices.i;
    final need = sv.passesFor(t);
    final todo = need.where((x) => !t.booked.contains(x.s.id)).toList();
    final rent = sv.forTrip(t, 'rental').length, guide = sv.forTrip(t, 'guide').length;
    if (need.isEmpty && rent == 0 && guide == 0) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (todo.isNotEmpty)
        Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          decoration: BoxDecoration(
            color: TG.warn.withValues(alpha: .08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: TG.warn.withValues(alpha: .35)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.confirmation_number_outlined, size: 20, color: TG.warn),
              gap(8),
              Expanded(
                  child: Text(todo.length == 1 ? 'Book a gate pass before you go' : 'Book ${todo.length} gate passes before you go',
                      style: const TextStyle(fontWeight: FontWeight.w700))),
            ]),
            for (final x in todo)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: mu('${x.s.name} — for ${_few(x.at)}. ${passWhen(x.s, t)}.', size: TS.m),
              ),
            gap(6),
            OutlinedButton(onPressed: () => openServices(context, t: t, kind: 'pass'), child: const Text('See how to book')),
          ]),
        ),
      Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Wrap(spacing: 6, runSpacing: 6, children: [
          if (rent > 0)
            ActionChip(
                avatar: const Icon(Icons.two_wheeler, size: 18),
                label: Text('Bike & car rentals ($rent)'),
                onPressed: () => openServices(context, t: t)),
          if (guide > 0)
            ActionChip(
                avatar: const Icon(Icons.hiking, size: 18),
                label: Text('Guides ($guide)'),
                onPressed: () => openServices(context, t: t, kind: 'guide')),
          if (need.isNotEmpty && todo.isEmpty)
            ActionChip(
                avatar: Icon(Icons.check_circle_outline, size: 18, color: TG.ok),
                label: const Text('Gate passes booked'),
                onPressed: () => openServices(context, t: t, kind: 'pass')),
        ]),
      ),
    ]);
  }
}

String _few(List<String> l) => l.length <= 2 ? l.join(' and ') : '${l.take(2).join(', ')} and ${l.length - 2} more';

/// In the place details: "Gate pass needed", "Guides", "Rentals".
class PlaceServices extends StatelessWidget {
  final Place p;
  const PlaceServices(this.p, {super.key});
  @override
  Widget build(BuildContext context) {
    final sv = LocalServices.i;
    final t = app.dest;
    final pass = sv.forPlace(p, kind: 'pass'), guide = sv.forPlace(p, kind: 'guide'), rent = sv.forPlace(p, kind: 'rental');
    final left = pass.where((s) => t == null || !t.booked.contains(s.id)).toList();
    Widget row(IconData ic, String x, String kind, {Color? color}) => Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(children: [
            Icon(ic, size: 18, color: color ?? TG.mu),
            gap(8),
            Expanded(
                child: Text(x, style: TextStyle(fontSize: TS.m, color: color, fontWeight: color != null ? FontWeight.w600 : null))),
            // a pass opens for the trip, so it can be ticked as booked there
            TextButton(
                onPressed: () => kind == 'pass' && t != null && sv.passesFor(t).isNotEmpty
                    ? openServices(context, t: t, kind: kind)
                    : openServices(context, p: p, kind: kind),
                child: const Text('Details')),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (left.isNotEmpty)
        row(Icons.confirmation_number_outlined, 'Gate pass needed: ${left.map((s) => s.name).join(', ')}. ${passWhen(left.first, t)}.', 'pass',
            color: TG.warn)
      else if (pass.isNotEmpty)
        row(Icons.check_circle_outline, 'Gate pass booked', 'pass', color: TG.ok),
      if (guide.isNotEmpty) row(Icons.hiking, '${guide.length} guide${guide.length > 1 ? 's' : ''} for this area', 'guide'),
      if (rent.isNotEmpty) row(Icons.two_wheeler, '${rent.length} bike / car rental${rent.length > 1 ? 's' : ''} nearby', 'rental'),
    ]);
  }
}

/// The pop-up after a trip with places that need a pass is saved or opened (see AppState.passCheck).
Future<void> passPopup(Trip t) async {
  final c = navKey.currentContext;
  if (c == null) return;
  final l = LocalServices.i.toBook(t);
  if (l.isEmpty) return;
  final see = await uiModal(c,
      title: l.length == 1 ? 'Book a gate pass' : 'Book gate passes',
      msg: '${t.titleText}: ${l.length == 1 ? 'this has' : 'these have'} to be booked before you go.',
      body: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final x in l)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.confirmation_number_outlined, size: 20, color: TG.warn),
              gap(8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(x.s.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                  mu('For ${_few(x.at)}'),
                  Text(passWhen(x.s, t), style: const TextStyle(color: TG.warn, fontSize: TS.m)),
                ]),
              ),
            ]),
          ),
      ]),
      ok: 'See how to book',
      cancel: 'Later');
  final c2 = navKey.currentContext;
  if (see && c2 != null && c2.mounted) openServices(c2, t: t, kind: 'pass');
}

// ---------------------------------------------------------------- admin
/// Admin → Rentals & guides: the list, and the form to add or change one.
class ServicesAdmin extends StatefulWidget {
  const ServicesAdmin({super.key});
  @override
  State<ServicesAdmin> createState() => _ServicesAdminState();
}

class _ServicesAdminState extends State<ServicesAdmin> {
  final q = TextEditingController();
  Future<List<LocalSvc>>? fut;
  String kind = '';

  /// The entry being added or changed (null = the list is shown).
  LocalSvc? edit;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    q.dispose();
    super.dispose();
  }

  void _load() {
    final f = Auth.withTok().then((_) => LocalServices.adminList(q.text.trim()));
    setState(() {
      fut = f;
    });
  }

  Future<void> _do(Future<void> Function() f, String msg) async {
    try {
      await Auth.withTok();
      await f();
      LocalServices.i.changed(app.dest);
      app.toast(msg);
    } catch (e) {
      app.toast(errMsg(e, 'Could not save. Try again.'));
    }
    if (mounted) _load();
  }

  Widget _card(LocalSvc s) => TgCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(_kindIcon(s.kind), color: TG.mk),
            gap(10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(s.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                mu(
                    [
                      s.area,
                      _radiusText(s.kind, s.radiusKm),
                      if (s.kind == 'rental') '${s.vehicles.length} vehicle${s.vehicles.length == 1 ? '' : 's'}',
                      s.phone,
                      s.hoursText,
                    ].where((x) => x.isNotEmpty).join(' · '),
                    size: TS.s),
              ]),
            ),
            Badge2(s.active ? 'Live' : 'Hidden', green: s.active),
          ]),
          gap(6),
          Wrap(spacing: 8, runSpacing: 6, children: [
            OutlinedButton.icon(
                onPressed: () => setState(() => edit = s), icon: const Icon(Icons.edit_outlined, size: 18), label: const Text('Edit')),
            OutlinedButton(
                onPressed: () => _do(() => LocalServices.setActive(s.id, !s.active), s.active ? 'Hidden from everyone' : 'Shown again'),
                child: Text(s.active ? 'Hide' : 'Show again')),
            OutlinedButton(
                onPressed: () async {
                  if (await uiConfirm(context, 'Delete “${s.name}”?', 'It is removed for good. Use Hide to take it off for a while.', 'Delete',
                      danger: true)) {
                    _do(() => LocalServices.remove(s.id), 'Deleted');
                  }
                },
                child: const Text('Delete')),
          ]),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final e = edit;
    if (e != null) {
      return SvcForm(e,
          key: ValueKey('${e.id}/${e.kind}'),
          onClose: (saved) {
            setState(() => edit = null);
            if (saved) _load();
          });
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      mu('Travellers see these on trips and places around the location you give. Places with a gate pass also show a reminder to book.'),
      gap(8),
      Wrap(spacing: 8, runSpacing: 6, children: [
        for (final k in _kinds)
          FilledButton.tonalIcon(
              onPressed: () => setState(() => edit = LocalSvc(kind: k.$1, radiusKm: k.$1 == 'pass' ? 0 : 30)),
              icon: Icon(k.$4, size: 18),
              label: Text('Add ${k.$2.toLowerCase()}')),
      ]),
      gap(12),
      Row(children: [
        Expanded(
            child: TextField(
                controller: q,
                decoration: const InputDecoration(hintText: 'Search by name or location'),
                onSubmitted: (_) => _load())),
        gap(6),
        OutlinedButton(onPressed: _load, child: const Text('Search')),
      ]),
      gap(8),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final k in [('', 'All'), for (final x in _kinds) (x.$1, x.$3)])
          ChoiceChip(label: Text(k.$2), selected: kind == k.$1, onSelected: (_) => setState(() => kind = k.$1)),
      ]),
      gap(8),
      FutureBuilder<List<LocalSvc>>(
        future: fut,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Skel(3);
          if (snap.hasError) return mu(errMsg(snap.error, 'Could not load the list.'));
          final l = (snap.data ?? const <LocalSvc>[]).where((s) => kind.isEmpty || s.kind == kind).toList();
          if (l.isEmpty) return mu('Nothing here yet.');
          return Column(children: [for (final s in l) _card(s)]);
        },
      ),
    ]);
  }
}

String _radiusText(String kind, double r) {
  final pass = kind == 'pass';
  return r <= 0 ? 'Only this place' : '${pass ? 'Everything' : 'Serves'} within ${r.round()} km';
}

class _VehicleRow {
  String type;
  final TextEditingController model, rate, reg;
  _VehicleRow([this.type = 'scooter', String n = '', String r = '', String g = ''])
      : model = TextEditingController(text: n),
        rate = TextEditingController(text: r),
        reg = TextEditingController(text: g);
  void dispose() {
    model.dispose();
    rate.dispose();
    reg.dispose();
  }
}

class SvcForm extends StatefulWidget {
  final LocalSvc s;
  final void Function(bool saved) onClose;
  const SvcForm(this.s, {super.key, required this.onClose});
  @override
  State<SvcForm> createState() => _SvcFormState();
}

class _SvcFormState extends State<SvcForm> {
  LocalSvc get s => widget.s;
  late final name = TextEditingController(text: s.name),
      area = TextEditingController(text: s.area),
      pos = TextEditingController(text: s.lat == 0 && s.lng == 0 ? '' : '${s.lat}, ${s.lng}'),
      address = TextEditingController(text: s.address),
      phone = TextEditingController(text: s.phone),
      whatsapp = TextEditingController(text: s.whatsapp),
      covers = TextEditingController(text: s.covers),
      price = TextEditingController(text: s.price),
      docs = TextEditingController(text: s.docs),
      days = TextEditingController(text: s.daysBefore > 0 ? '${s.daysBefore}' : ''),
      link = TextEditingController(text: s.link),
      note = TextEditingController(text: s.note);
  late final rows = [for (final v in s.vehicles) _VehicleRow(_vehicle(toS(v['t'])).$1, toS(v['n']), toS(v['r']), toS(v['g']))];
  late double radius = s.radiusKm;
  late bool allDay = s.allDay;
  late String opens = s.allDay ? '' : s.opens, closes = s.allDay ? '' : s.closes;
  late final closed = {...s.closed};

  /// The position was chosen on the map, or saved before: kept when the location's name is changed.
  late bool posMap = s.id.isNotEmpty;
  bool busy = false, locating = false;

  /// Save was tapped: every wrong box is marked. Before that, only boxes already left ([_left]).
  bool tried = false;
  final _left = <TextEditingController>{};
  String err = '';

  @override
  void initState() {
    super.initState();
    if (s.kind == 'rental' && rows.isEmpty) rows.add(_VehicleRow());
  }

  @override
  void dispose() {
    for (final c in [name, area, pos, address, phone, whatsapp, covers, price, docs, days, link, note]) {
      c.dispose();
    }
    for (final r in rows) {
      r.dispose();
    }
    super.dispose();
  }

  /// The position: as typed, or looked up from the location's name.
  Future<LL> _where() async {
    if (pos.text.trim().isNotEmpty) {
      final p = parseLatLng(pos.text);
      if (p != null) return p;
    }
    if (area.text.trim().isEmpty) throw 'Enter the location.';
    Geo.lastApprox = '';
    final g = await Geo.geocode(area.text.trim(), null, app.gpsPos);
    if (Geo.lastApprox.isNotEmpty) {
      throw 'Could not find “${area.text.trim()}”. Pick it from the suggestions, or choose it on the map.';
    }
    pos.text = '${g.lat.toStringAsFixed(5)}, ${g.lng.toStringAsFixed(5)}';
    return LL(g.lat, g.lng);
  }

  /// Choose the exact spot on a map; its address is filled in.
  Future<void> _map() async {
    var start = parseLatLng(pos.text);
    if (start == null && area.text.trim().isNotEmpty) {
      // open the map around the town already typed
      setState(() => locating = true);
      try {
        final g = await Geo.geocode(area.text.trim(), null, app.gpsPos);
        start = LL(g.lat, g.lng);
      } catch (_) {}
      if (!mounted) return;
      setState(() => locating = false);
    }
    final r = await pickOnMap(context, start: start, title: s.kind == 'pass' ? 'Where is the place?' : 'Where is it?');
    if (r == null || !mounted) return;
    setState(() {
      pos.text = '${r.at.a.toStringAsFixed(5)}, ${r.at.o.toStringAsFixed(5)}';
      posMap = true;
      err = '';
      if (s.kind == 'pass') {
        // the address there is the booking office's, not the place's
        if (area.text.trim().isEmpty) area.text = r.name.isNotEmpty ? r.name : r.town;
        return;
      }
      if (area.text.trim().isEmpty) area.text = r.town.isNotEmpty ? r.town : r.name;
      if (r.address.isEmpty) return;
      final was = address.text;
      address.text = r.address;
      if (was.trim().isNotEmpty && was != r.address) {
        app.toast('Address taken from the map', btn: 'Undo', ms: 7000, fn: () {
          if (mounted) address.text = was;
        });
      }
    });
  }

  /// What is still missing ('' = nothing).
  String _missing() {
    if (name.text.trim().isEmpty) return 'Enter the name.';
    if (area.text.trim().isEmpty) return 'Enter the location.';
    if (s.kind != 'pass' && phone.text.trim().isEmpty && whatsapp.text.trim().isEmpty) return 'Enter a mobile or WhatsApp number.';
    final ph = _phoneErr(phone.text);
    if (ph.isNotEmpty) return ph;
    final wa = _waErr(whatsapp.text);
    if (wa.isNotEmpty) return wa;
    for (final r in rows) {
      final e = _regErr(r);
      if (e.isNotEmpty) return 'Vehicle number “${r.reg.text.trim()}”: $e';
    }
    if (!allDay && opens.isEmpty != closes.isEmpty) return 'Choose both the opening and the closing time.';
    return '';
  }

  String _phoneErr(String v) => s.kind == 'pass' ? officePhoneErr(v) : mobilesErr(v);
  String _waErr(String v) => v.contains(',') ? 'Enter one WhatsApp number only' : mobilesErr(v);

  /// A bicycle has no number. The same number can't be on two vehicles.
  String _regErr(_VehicleRow r) {
    if (r.type == 'cycle') return '';
    final e = vehicleErr(r.reg.text), n = vehicleNo(r.reg.text);
    if (e.isNotEmpty || n == null) return e;
    return rows.any((x) => x != r && x.type != 'cycle' && vehicleNo(x.reg.text) == n) ? 'Already entered for another vehicle' : '';
  }

  /// The error shown under a box: only once it was left, or Save was tapped.
  String? _shown(TextEditingController c, String e) => e.isNotEmpty && (tried || _left.contains(c)) ? e : null;

  /// Marks a box as left when the cursor leaves it.
  Widget _watch(TextEditingController c, Widget child) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (on) {
          if (!on && mounted) setState(() => _left.add(c));
        },
        child: child,
      );

  Future<void> _save() async {
    setState(() => tried = true);
    final bad = _missing();
    if (bad.isNotEmpty) {
      setState(() => err = bad);
      return;
    }
    setState(() {
      busy = true;
      err = '';
    });
    try {
      final p = await _where();
      var url = link.text.trim();
      if (url.isNotEmpty && !url.contains('://')) url = 'https://$url';
      final n = LocalSvc(
        id: s.id,
        kind: s.kind,
        name: name.text.trim(),
        area: area.text.trim(),
        lat: p.a,
        lng: p.o,
        radiusKm: radius,
        address: address.text.trim(),
        phone: s.kind == 'pass' ? phone.text.trim() : mobilesTidy(phone.text),
        whatsapp: mobilesTidy(whatsapp.text),
        opens: allDay ? '00:00' : opens,
        closes: allDay ? '24:00' : closes,
        closed: closed,
        vehicles: [
          for (final r in rows)
            if (r.model.text.trim().isNotEmpty || r.rate.text.trim().isNotEmpty || r.reg.text.trim().isNotEmpty)
              {
                't': r.type,
                'n': r.model.text.trim(),
                if (r.type != 'cycle') 'g': vehicleNo(r.reg.text) ?? '',
                'r': r.rate.text.trim(),
              }
        ],
        covers: covers.text.trim(),
        price: price.text.trim(),
        docs: docs.text.trim(),
        daysBefore: toI(days.text.trim()),
        link: url,
        note: note.text.trim(),
      );
      await Auth.withTok();
      await LocalServices.save(n);
      LocalServices.i.changed(app.dest);
      app.toast(s.active ? '“${n.name}” is saved and visible to everyone' : '“${n.name}” is saved (still hidden)');
      widget.onClose(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        err = errMsg(e, 'Could not save. Try again.');
        busy = false;
      });
    }
  }

  Widget _f(TextEditingController c, String label, {String hint = '', int max = 120, int lines = 1, TextInputType? type, String Function(String v)? check}) {
    final e = check == null ? null : _shown(c, check(c.text));
    final box = TextField(
      controller: c,
      maxLength: max,
      maxLines: lines,
      keyboardType: type,
      onChanged: check == null ? null : (_) => setState(() {}), // the error goes away as soon as it is right
      decoration: InputDecoration(labelText: label, hintText: hint, counterText: '', errorText: e, errorMaxLines: 3),
    );
    return Padding(padding: const EdgeInsets.only(bottom: 10), child: check == null ? box : _watch(c, box));
  }

  Widget _time(String label, String v, ValueChanged<String> on) => Expanded(
        child: InkWell(
          onTap: () async {
            final m = v.isEmpty ? (label == 'Opens' ? 9 * 60 : 20 * 60) : toI(v.split(':').first) * 60 + toI(v.split(':').last);
            final t = await showTimePicker(
                context: context, initialTime: TimeOfDay(hour: (m ~/ 60) % 24, minute: m % 60), helpText: label);
            if (t != null && mounted) setState(() => on('${two(t.hour)}:${two(t.minute)}'));
          },
          child: InputDecorator(
            decoration: InputDecoration(labelText: label),
            child: Text(v.isEmpty ? 'Choose' : hm(DateTime(2000, 1, 1, toI(v.split(':').first), toI(v.split(':').last)))),
          ),
        ),
      );

  Widget _vehicleRow(int i) {
    final r = rows[i];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: TG.bd)),
      child: Row(children: [
        Expanded(
          child: Column(children: [
            DropdownButtonFormField<String>(
              initialValue: r.type,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Vehicle'),
              items: [for (final v in _vehicles) DropdownMenuItem(value: v.$1, child: Text(v.$2))],
              onChanged: (v) => setState(() => r.type = v ?? r.type),
            ),
            gap(8),
            TextField(
                controller: r.model,
                maxLength: 80,
                decoration: const InputDecoration(labelText: 'Model', hintText: 'e.g. Honda Activa 6G', counterText: '')),
            gap(8),
            if (r.type != 'cycle') ...[
              _watch(
                r.reg,
                TextField(
                    controller: r.reg,
                    maxLength: 16,
                    textCapitalization: TextCapitalization.characters,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                        labelText: 'Registration number (optional)',
                        hintText: 'e.g. GA 03 AB 1234',
                        counterText: '',
                        errorText: _shown(r.reg, _regErr(r)),
                        errorMaxLines: 2)),
              ),
              gap(8),
            ],
            TextField(
                controller: r.rate,
                maxLength: 60,
                decoration: const InputDecoration(labelText: 'Rent', hintText: 'e.g. ₹400 / day', counterText: '')),
          ]),
        ),
        IconButton(
            tooltip: 'Remove vehicle',
            onPressed: () {
              final gone = rows[i];
              setState(() => rows.removeAt(i));
              // its boxes are still on screen until the next frame
              WidgetsBinding.instance.addPostFrameCallback((_) => gone.dispose());
            },
            icon: Icon(Icons.delete_outline, color: TG.coral)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final k = _kinds.firstWhere((x) => x.$1 == s.kind, orElse: () => _kinds.first);
    final pass = s.kind == 'pass', guide = s.kind == 'guide', rental = s.kind == 'rental';
    const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final radii = {if (pass) 0.0, 2.0, 5.0, 10.0, 20.0, 30.0, 50.0, 100.0, radius}.toList()..sort();
    Widget head(String t) => Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 8), child: Text(t, style: const TextStyle(fontWeight: FontWeight.w700)));
    return TgCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(k.$4, color: TG.mk),
          gap(10),
          Expanded(
              child: Text(s.id.isEmpty ? 'Add ${k.$2.toLowerCase()}' : 'Edit ${k.$2.toLowerCase()}',
                  style: const TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
          IconButton(tooltip: 'Close', onPressed: busy ? null : () => widget.onClose(false), icon: const Icon(Icons.close)),
        ]),
        gap(8),
        _f(
            name,
            pass
                ? 'Pass name'
                : guide
                    ? 'Guide name'
                    : 'Shop / owner name',
            hint: pass ? 'e.g. Forest entry permit' : ''),
        head(pass ? 'Which place needs it?' : 'Location'),
        AcField(
          ctrl: area,
          hint: pass ? 'Tourist place, e.g. Dudhsagar Falls' : 'Town or tourist place, e.g. Goa',
          myLoc: false,
          onChanged: (_) {
            if (!posMap && pos.text.isNotEmpty) setState(() => pos.text = ''); // another location: looked up again
          },
          onPick: (e) {
            if (!isFin(e.a) || !isFin(e.o)) return;
            // keep the exact spot chosen on the map when this is only its town
            final was = posMap ? parseLatLng(pos.text) : null;
            if (was != null && hav(was.a, was.o, e.a, e.o) < 50) return;
            setState(() {
              pos.text = '${e.a.toStringAsFixed(5)}, ${e.o.toStringAsFixed(5)}';
              posMap = false;
            });
          },
        ),
        gap(10),
        TextField(
          controller: pos,
          readOnly: true,
          onTap: locating ? null : _map,
          decoration: InputDecoration(
            labelText: 'Exact position',
            hintText: 'Tap to choose on the map',
            helperText: posMap ? null : 'Tap to place the pin on the exact spot',
            prefixIcon: Icon(Icons.place_outlined, color: TG.coral),
            suffixIcon: locating ? Padding(padding: const EdgeInsets.all(14), child: spin(16)) : const Icon(Icons.map_outlined),
          ),
        ),
        gap(10),
        DropdownButtonFormField<double>(
          initialValue: radius,
          isExpanded: true,
          decoration: InputDecoration(labelText: pass ? 'Pass applies to' : 'Show for trips'),
          items: [
            for (final r in radii)
              DropdownMenuItem(value: r, child: Text(r == 0 ? 'Only this place' : '${pass ? 'Everything within' : 'Within'} ${r.round()} km'))
          ],
          onChanged: (v) => radius = v ?? radius,
        ),
        gap(10),
        _f(address, pass ? 'Office / counter address (optional)' : 'Address', max: 300, lines: 2),
        head('Contact'),
        _f(phone, pass ? 'Phone (optional)' : 'Mobile number', hint: 'More than one: separate with a comma', max: 60, check: _phoneErr),
        _f(whatsapp, 'WhatsApp number (optional)', max: 30, type: TextInputType.phone, check: _waErr),
        _f(link, pass ? 'Booking website' : 'Website (optional)', hint: 'https://…', max: 400, type: TextInputType.url),
        head(pass ? 'Counter timings (optional)' : 'Opening hours'),
        SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: allDay,
            title: const Text('Open 24 hours'),
            onChanged: (v) => setState(() => allDay = v)),
        if (!allDay) ...[
          Row(children: [
            _time('Opens', opens, (v) => opens = v),
            gap(8),
            _time('Closes', closes, (v) => closes = v),
            if (opens.isNotEmpty || closes.isNotEmpty)
              IconButton(
                  tooltip: 'Clear the times',
                  onPressed: () => setState(() {
                        opens = '';
                        closes = '';
                      }),
                  icon: const Icon(Icons.close)),
          ]),
          gap(8),
        ],
        mu('Closed on'),
        gap(4),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (var d = 1; d <= 7; d++)
            FilterChip(
                label: Text(wd[d - 1]),
                showCheckmark: false,
                selected: closed.contains(d),
                onSelected: (v) => setState(() => v ? closed.add(d) : closed.remove(d))),
        ]),
        gap(10),
        if (rental) ...[
          head('Vehicles'),
          for (var i = 0; i < rows.length; i++) KeyedSubtree(key: ObjectKey(rows[i]), child: _vehicleRow(i)),
          OutlinedButton.icon(
              onPressed: rows.length >= 40 ? null : () => setState(() => rows.add(_VehicleRow())),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add a vehicle')),
          gap(12),
          _f(docs, 'Documents and deposit', hint: 'e.g. Driving licence, Aadhaar copy, ₹2000 deposit', max: 300),
        ],
        if (guide) ...[
          _f(covers, 'Treks / places and languages', hint: 'e.g. Kudremukh, Netravati · Kannada, English, Tamil', max: 500, lines: 2),
          _f(price, 'Charge', hint: 'e.g. ₹1500 / day for up to 6 people'),
        ],
        if (pass) ...[
          _f(days, 'Book how many days before? (optional)', hint: 'e.g. 3', max: 3, type: TextInputType.number),
          _f(price, 'Pass fee (optional)', hint: 'e.g. ₹200 per person'),
          _f(docs, 'Documents to carry (optional)', hint: 'e.g. Aadhaar card, printed pass', max: 300),
        ],
        _f(note, 'Note for travellers (optional)', max: 500, lines: 3),
        mu('Everyone using the app sees these details. Ask the person before adding their private number.', size: TS.s),
        if (err.isNotEmpty) ...[gap(8), Text(err, style: const TextStyle(color: TG.bad))],
        gap(10),
        if (busy)
          Row(children: [spin(), gap(8), const Text('Saving…')])
        else
          Wrap(spacing: 8, children: [
            FilledButton(onPressed: _save, child: const Text('Save')),
            OutlinedButton(onPressed: () => widget.onClose(false), child: const Text('Cancel')),
          ]),
      ]),
    );
  }
}
