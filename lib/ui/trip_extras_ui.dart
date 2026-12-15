import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/budget.dart';
import '../services/day_plan.dart';
import '../services/diary_store.dart';
import '../services/map_extras.dart';
import '../services/net.dart';
import '../services/photo_diary.dart';
import '../services/place_files.dart';
import '../services/templates.dart';
import 'common.dart';

// ---------------------------------------------------------------- 💰 budget
void openBudget(BuildContext context, Trip t) {
  showAppSheet(useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => FractionallySizedBox(heightFactor: .88, child: _BudgetSheet(t)));
}

class _BudgetSheet extends StatefulWidget {
  final Trip t;
  const _BudgetSheet(this.t);
  @override
  State<_BudgetSheet> createState() => _BudgetSheetState();
}

class _BudgetSheetState extends State<_BudgetSheet> {
  late final Budget b = Budget.of(widget.t);
  // the trip already started (or is done): open on what was actually spent
  late String view = widget.t.spend.isNotEmpty || widget.t.done ? 'spent' : 'plan';
  late final TextEditingController mil = TextEditingController(text: _n(Budget.mileage)),
      price = TextEditingController(text: _n(Budget.fuelPrice)),
      food = TextEditingController(text: _n(b.food)),
      stay = TextEditingController(text: _n(b.stay)),
      tolls = TextEditingController(text: _n(b.tolls)),
      other = TextEditingController(text: _n(b.other));

  static String _n(double v) => v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(1);

  void _save() {
    Budget.mileage = toD(mil.text, Budget.mileage);
    Budget.fuelPrice = toD(price.text, Budget.fuelPrice);
    b
      ..food = toD(food.text)
      ..stay = toD(stay.text)
      ..tolls = toD(tolls.text)
      ..other = toD(other.text)
      ..save(widget.t);
    setState(() {});
  }

  /// Plan → Clear: empty this trip's estimate (people back to 2). Mileage and fuel price stay — they are your
  /// vehicle's, used for every trip. "Undo" puts everything back.
  void _clear() {
    final was = (p: b.people, f: food.text, s: stay.text, t: tolls.text, o: other.text, r: b.ret);
    b.people = 2;
    b.ret = true;
    for (final c in [food, stay, tolls, other]) {
      c.clear();
    }
    _save();
    app.toast('Estimate cleared', btn: 'Undo', ms: 7000, fn: () {
      if (!mounted) return;
      b.people = was.p;
      b.ret = was.r;
      food.text = was.f;
      stay.text = was.s;
      tolls.text = was.t;
      other.text = was.o;
      _save();
    });
  }

  Widget _f(String label, TextEditingController c, {String suffix = ''}) => Expanded(
        child: TextField(
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) => _save(),
          decoration: InputDecoration(labelText: label, suffixText: suffix),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final a = app, t = widget.t;
    final open = a.dest?.id == t.id;
    // road: start → destination; tour: between the places (known once the trip is on the map)
    final road = t.route?.km ?? 0;
    var tour = 0.0;
    if (open && a.tour != null) {
      for (final l in a.tour!.legs) {
        tour += l.km;
      }
    } else if (t.stats != null) {
      tour = t.stats!.km;
    }
    final places = open ? a.order.map((o) => o.p).toList() : t.chosen;
    final s = b.sum(t, places, road, tour);
    Widget row(String l, double v, {String sub = '', bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600)),
              if (sub.isNotEmpty) mu(sub, size: 12),
            ])),
            Text(Budget.rupees(v), style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600, fontSize: bold ? 18 : 14)),
          ]),
        );
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 14, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: ListView(children: [
        Row(children: [
          Icon(Icons.savings_outlined, color: TG.mk),
        gap(10),
        const Expanded(child: Text('Trip budget', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
          IconButton(tooltip: 'Close', onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close)),
        ]),
        mu(t.titleText),
        gap(10),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [
            const ButtonSegment(value: 'plan', label: Text('Plan'), icon: Icon(Icons.calculate_outlined, size: 18)),
            ButtonSegment(
                value: 'spent',
                label: Text(t.spend.isEmpty ? 'Spent' : 'Spent · ${Budget.rupees(Spend.sums(t).total)}', maxLines: 1),
                icon: const Icon(Icons.receipt_long_outlined, size: 18)),
          ],
          selected: {view},
          onSelectionChanged: (v) => setState(() => view = v.first),
        ),
        gap(10),
        if (view == 'spent') _SpentView(t, estimate: s.total, onChange: () => setState(() {})) else ...[
        Row(children: [
          const Expanded(child: Text('Your estimate', style: TextStyle(fontWeight: FontWeight.w700))),
          TextButton.icon(onPressed: _clear, icon: const Icon(Icons.delete_sweep_outlined, size: 20), label: const Text('Clear')),
        ]),
        Row(children: [
          const Text('People', style: TextStyle(fontWeight: FontWeight.w600)),
          const Spacer(),
          IconButton(tooltip: 'Less', 
              onPressed: b.people > 1
                  ? () {
                      b.people--;
                      _save();
                    }
                  : null,
              icon: const Icon(Icons.remove_circle_outline)),
          Text('${b.people}', style: const TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w800)),
          IconButton(tooltip: 'More', 
              onPressed: () {
                b.people++;
                _save();
              },
              icon: const Icon(Icons.add_circle_outline)),
        ]),
        Row(children: [_f('Mileage', mil, suffix: 'km/l'), gap(10), _f('Fuel price', price, suffix: '₹/l')]),
        mu('Mileage and fuel price are kept for all your trips.', size: 11.5),
        gap(8),
        Row(children: [_f('Food / person / day', food, suffix: '₹'), gap(10), _f('Stay / night', stay, suffix: '₹')]),
        gap(8),
        Row(children: [_f('Tolls', tolls, suffix: '₹'), gap(10), _f('Other', other, suffix: '₹')]),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: b.ret,
          title: const Text('Include the drive back home'),
          onChanged: (v) {
            b.ret = v;
            _save();
          },
        ),
        const Divider(),
        row('Fuel', s.fuel,
            sub: '${s.km.toStringAsFixed(0)} km${road > 0 ? ' (${road.toStringAsFixed(0)} km road${b.ret ? ' × 2' : ''} + ${tour.toStringAsFixed(0)} km between places)' : ''} · ${s.litres.toStringAsFixed(1)} litres'),
        row('Entry fees', s.fees,
            sub: '${places.length - s.unknownFees} of ${places.length} places known${s.unknownFees > 0 ? ' · add missing fees in the place details' : ''}'),
        row('Food', s.food, sub: '${b.people} × ${t.nDays} day${t.nDays > 1 ? 's' : ''}'),
        if (b.stay > 0) row('Stay', s.stay, sub: '${t.nDays - 1} night${t.nDays - 1 == 1 ? '' : 's'}'),
        if (b.tolls > 0) row('Tolls', b.tolls),
        if (b.other > 0) row('Other', b.other),
        const Divider(),
        row('Total', s.total, bold: true),
        row('Each person pays', s.each, bold: true, sub: 'split equally among ${b.people}'),
        gap(6),
        mu('Track what everyone actually paid in the “Spent” tab above.', size: 12),
        ],
      ]),
    );
  }
}

/// Budget → Spent: what was actually spent — fuel, breakfast / lunch / dinner / snacks, stay, others with a
/// remark — who paid how much, and who owes whom when it is split equally.
class _SpentView extends StatefulWidget {
  final Trip t;
  final double estimate;
  final VoidCallback onChange;
  const _SpentView(this.t, {required this.estimate, required this.onChange});
  @override
  State<_SpentView> createState() => _SpentViewState();
}

class _SpentViewState extends State<_SpentView> {
  String cat = 'fuel';
  String who = 'Me';
  late int day = _today();
  final amt = TextEditingController(), note = TextEditingController();
  String show = 'kind'; // the totals by kind, by person, or every payment

  Trip get t => widget.t;

  /// Today's trip day (0 = the first day), or the first day.
  int _today() {
    final f = parseYmd(t.dFrom);
    if (f == null) return 0;
    final d = DateTime.now().difference(DateTime(f.year, f.month, f.day)).inDays;
    return d.clamp(0, t.nDays - 1);
  }

  @override
  void dispose() {
    amt.dispose();
    note.dispose();
    super.dispose();
  }

  void _saved() {
    app.saveTrip(t);
    setState(() {});
    widget.onChange();
  }

  void _add() {
    if (t.done) return; // a completed trip's spending is closed
    final v = toD(amt.text.replaceAll(',', '').trim());
    if (v <= 0) {
      app.toast('Enter how much was spent');
      return;
    }
    final r = cat == 'other' ? note.text.trim() : ''; // a remark only goes with "Others"
    if (cat == 'other' && r.isEmpty) {
      app.toast('Add a remark — what was it for?');
      return;
    }
    t.spend.add(Spend.make(cat, v, who, r, day));
    amt.clear();
    note.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    _saved();
    app.toast('${Spend.cat(cat).emoji} ${Budget.rupees(v)} added${who != 'Me' ? ' · paid by $who' : ''}');
  }

  void _remove(Map<String, dynamic> e) {
    final i = t.spend.indexOf(e);
    if (i < 0) return;
    t.spend.removeAt(i);
    _saved();
    app.toast('Removed ${Budget.rupees(toD(e['amt']))}', btn: 'Undo', ms: 6000, fn: () {
      t.spend.insert(math.min(i, t.spend.length), e);
      _saved();
    });
  }

  Future<void> _addPerson() async {
    final c = TextEditingController();
    final n = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('Add a person'),
              content: TextField(
                  controller: c,
                  autofocus: true,
                  maxLength: 30,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Name', counterText: ''),
                  onSubmitted: (v) => Navigator.pop(ctx, v.trim())),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Add')),
              ],
            ));
    if (n == null || n.isEmpty) return;
    if (Spend.people(t).any((x) => x.toLowerCase() == n.toLowerCase())) {
      app.toast('$n is already in the list');
      return;
    }
    t.crew.add(n);
    who = n;
    _saved();
  }

  void _removePerson(String n) {
    if (t.spend.any((e) => toS(e['who']) == n)) {
      app.toast('$n has paid for something — remove those first');
      return;
    }
    t.crew.remove(n);
    if (who == n) who = 'Me';
    _saved();
  }

  String _catText(Map<String, double> m) {
    final l = m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return l.map((e) => '${Spend.cat(e.key).emoji} ${Budget.rupees(e.value)}').join('  ');
  }

  @override
  Widget build(BuildContext context) {
    final ppl = Spend.people(t);
    if (!ppl.contains(who)) who = 'Me';
    if (day >= t.nDays) day = 0;
    final sm = Spend.sums(t);
    final food = Spend.food.fold<double>(0, (s, c) => s + (sm.byCat[c] ?? 0));
    final st = Spend.settle(sm.byWho, ppl);
    final nd = t.nDays;
    final list = Spend.of(t);
    Widget line(String l, double v, {String sub = '', bool bold = false, double pad = 0}) => Padding(
          padding: EdgeInsets.only(left: pad, top: 3, bottom: 3),
          child: Row(children: [
            Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600, fontSize: pad > 0 ? TS.s + 1 : null)),
              if (sub.isNotEmpty) mu(sub, size: 12),
            ])),
            Text(Budget.rupees(v), style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600, fontSize: bold ? 17 : 14)),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (t.done) ...[
        // the trip is over: no more payments; how the money went, as a dashboard
        FilledButton.icon(
            onPressed: null, icon: const Icon(Icons.lock_outline), label: const Text('Trip completed — adding is closed')),
        gap(12),
        if (list.isNotEmpty) _SpendDashboard(t),
      ] else ...[
      // ---- who is on the trip ----
      const Text('Who paid', style: TextStyle(fontWeight: FontWeight.w700)),
      gap(4),
      Wrap(spacing: 6, runSpacing: 4, children: [
        for (final n in ppl)
          InputChip(
            label: Text(n),
            selected: who == n,
            onSelected: (_) => setState(() => who = n),
            onDeleted: n == 'Me' ? null : () => _removePerson(n),
            deleteButtonTooltipMessage: 'Remove $n',
          ),
        ActionChip(avatar: const Icon(Icons.person_add_alt, size: 18), label: const Text('Add person'), onPressed: _addPerson),
      ]),
      gap(10),
      // ---- what for ----
      const Text('Spent on', style: TextStyle(fontWeight: FontWeight.w700)),
      gap(4),
      Wrap(spacing: 6, runSpacing: 4, children: [
        for (final c in Spend.cats)
          ChoiceChip(
              label: Text('${c.emoji} ${c.label}'),
              selected: cat == c.id,
              onSelected: (_) => setState(() {
                    cat = c.id;
                    if (cat != 'other') note.clear(); // the remark is only for "Others"
                  })),
      ]),
      gap(8),
      Row(children: [
        SizedBox(
            width: 120,
            child: TextField(
                controller: amt,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Amount', prefixText: '₹ '))),
        gap(10),
        if (nd > 1)
          DropdownButton<int>(
            value: day,
            underline: const SizedBox.shrink(),
            items: [for (var d = 0; d < nd; d++) DropdownMenuItem(value: d, child: Text('Day ${d + 1}'))],
            onChanged: (v) => setState(() => day = v ?? day),
          ),
      ]),
      TextField(
        controller: note,
        enabled: cat == 'other', // only "Others" needs saying what it was
        maxLength: 120,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
            labelText: cat == 'other' ? 'Remark (what was it for?)' : 'Remark — for Others only',
            hintText: cat == 'other' ? 'e.g. Jeep safari, rain coats, tips' : null,
            counterText: ''),
        onSubmitted: (_) => _add(),
      ),
      gap(8),
      FilledButton.icon(
          onPressed: _add,
          icon: const Icon(Icons.add),
          label: Text('Add ${Spend.cat(cat).label.toLowerCase()}${who != 'Me' ? ' paid by $who' : ''}')),
      ],
      const Divider(height: 28),
      if (list.isEmpty)
        mu('Nothing spent yet. Add each payment as it happens — fuel, breakfast, lunch, dinner, snacks, stay or anything else with a remark.')
      else ...[
        line('Spent so far', sm.total,
            bold: true,
            sub: widget.estimate > 0
                ? (sm.total <= widget.estimate
                    ? '${Budget.rupees(widget.estimate - sm.total)} left of the ${Budget.rupees(widget.estimate)} plan'
                    : '${Budget.rupees(sm.total - widget.estimate)} over the ${Budget.rupees(widget.estimate)} plan')
                : ''),
        gap(4),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [
            const ButtonSegment(value: 'kind', label: Text('By kind')),
            const ButtonSegment(value: 'person', label: Text('By person')),
            ButtonSegment(value: 'list', label: Text('Payments (${list.length})', maxLines: 1)),
          ],
          selected: {show},
          onSelectionChanged: (v) => setState(() => show = v.first),
        ),
        gap(4),
        if (show == 'kind') ...[
          for (final c in Spend.cats)
            if (!Spend.food.contains(c.id) && (sm.byCat[c.id] ?? 0) > 0) line('${c.emoji} ${c.label}', sm.byCat[c.id]!),
          if (food > 0) ...[
            line('🍴 Food', food),
            for (final c in Spend.cats)
              if (Spend.food.contains(c.id) && (sm.byCat[c.id] ?? 0) > 0) line('${c.emoji} ${c.label}', sm.byCat[c.id]!, pad: 18),
          ],
        ] else if (show == 'person') ...[
          for (final n in [...ppl, ...sm.byWho.keys.where((k) => !ppl.contains(k))])
            if ((sm.byWho[n] ?? 0) > 0 || ppl.length > 1)
              line(n == 'Me' ? 'You' : n, sm.byWho[n] ?? 0, sub: _catText(sm.whoCat[n] ?? const {})),
          if (ppl.length > 1) ...[
            gap(6),
            mu('Split equally: ${Budget.rupees(sm.total / ppl.length)} each (${ppl.length} people)', size: 12.5),
            if (st.isEmpty) mu('Everyone has paid their share 👍', size: 12.5),
            for (final x in st)
              Text('${x.$1 == 'Me' ? 'You' : x.$1} → ${x.$2 == 'Me' ? 'you' : x.$2}: ${Budget.rupees(x.$3)}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ] else ...[
        for (final e in list)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: Text(Spend.cat(toS(e['cat'])).emoji, style: const TextStyle(fontSize: 22)),
            title: Text(
                '${Spend.cat(toS(e['cat'])).label} · ${Budget.rupees(toD(e['amt']))}',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: mu(
                [
                  '${toS(e['who']).isEmpty || toS(e['who']) == 'Me' ? 'You' : toS(e['who'])} paid',
                  if (nd > 1) 'Day ${toI(e['day']) + 1}',
                  ftShort(toI(e['t'])),
                  if (toS(e['note']).isNotEmpty) '“${toS(e['note'])}”',
                ].join(' · '),
                size: 12),
            trailing: t.done
                ? null
                : IconButton(
                    tooltip: 'Remove', onPressed: () => _remove(e), icon: Icon(Icons.delete_outline, color: TG.coral, size: 20)),
          ),
        ],
      ],
    ]);
  }
}

// ---------------------------------------------------------------- 🏨 🍽 stay / eat near each night's end point
final _stayCat = RegExp(r'hotel|lodging|resort|guest_house|hostel|homestay|motel|inn|bed_and_breakfast|cottage|holiday', caseSensitive: false);
final _stayName = RegExp(r'hotel|resort|lodge|inn\b|residency|homestay|cottage|guest house|stay\b', caseSensitive: false);
final _eatCat = RegExp(r'restaurant|cafe|food|eatery|dhaba|bakery|tea|coffee|diner|bistro|canteen', caseSensitive: false);
final _eatName = RegExp(r'restaurant|hotel .*veg|mess\b|dhaba|cafe|bhavan|biryani|tiffin|food', caseSensitive: false);

/// Where to stay or eat near the last place of day [day].
void openStayEat(BuildContext context, int day) {
  final a = app;
  final l = a.order.where((o) => o.day == day).toList();
  if (l.isEmpty) return;
  final end = l.last.p;
  showAppSheet(useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => FractionallySizedBox(heightFactor: .8, child: _StayEat(end, day))).whenComplete(() => MapExtras.i.clear('stay'));
}

class _StayEat extends StatefulWidget {
  final Place end;
  final int day;
  const _StayEat(this.end, this.day);
  @override
  State<_StayEat> createState() => _StayEatState();
}

class _StayEatState extends State<_StayEat> {
  bool eat = false, busy = true;
  List<(PFPlace, double)> l = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => busy = true);
    final e = widget.end;
    final r = PlaceFiles.on
        ? await PlaceFiles.nearBy(e.a, e.o, 5, eat ? _eatCat : _stayCat, name: eat ? _eatName : _stayName, limit: 25)
        : <(PFPlace, double)>[];
    if (!mounted) return;
    MapExtras.i.set('stay', [for (final x in r) XPt(LL(x.$1.a, x.$1.o), eat ? 'R' : 'H', eat ? '#c2185b' : '#5e35b1', label: x.$1.n)]);
    setState(() {
      l = r;
      busy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.end;
    final town = (app.dest?.name ?? e.n).split(',').first;
    final f = parseYmd(app.dest?.dFrom);
    final ci = f == null ? '' : ymd(f.add(Duration(days: widget.day)));
    final co = f == null ? '' : ymd(f.add(Duration(days: widget.day + 1)));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: ListView(children: [
        Row(children: [
          Expanded(
              child: Text('Day ${widget.day + 1} · ${eat ? 'Eat' : 'Stay'} near ${e.n}',
                  style: const TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w800))),
          IconButton(tooltip: 'Close', onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close)),
        ]),
        Wrap(spacing: 8, children: [
          ChoiceChip(
              avatar: const Icon(Icons.hotel_outlined, size: 18),
                label: const Text('Stay'),
              selected: !eat,
              onSelected: (_) {
                eat = false;
                _load();
              }),
          ChoiceChip(
              avatar: const Icon(Icons.restaurant_outlined, size: 18),
                label: const Text('Eat'),
              selected: eat,
              onSelected: (_) {
                eat = true;
                _load();
              }),
        ]),
        gap(8),
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (!eat)
            OutlinedButton(
                onPressed: () => openUrl('https://www.makemytrip.com/hotels/hotel-listing/?city=${Uri.encodeComponent(town)}'
                    '${ci.isNotEmpty ? '&checkin=${ci.replaceAll('-', '').substring(4)}${ci.substring(0, 4)}&checkout=${co.replaceAll('-', '').substring(4)}${co.substring(0, 4)}' : ''}'),
                child: const Text('MakeMyTrip ↗')),
          if (!eat)
            OutlinedButton(
                onPressed: () => openUrl('https://www.booking.com/searchresults.html?ss=${Uri.encodeComponent(town)}'
                    '${ci.isNotEmpty ? '&checkin=$ci&checkout=$co' : ''}'),
                child: const Text('Booking.com ↗')),
          OutlinedButton(
              onPressed: () =>
                  openUrl('https://www.google.com/maps/search/${Uri.encodeComponent(eat ? 'restaurants' : 'hotels')}/@${e.a},${e.o},14z'),
              child: const Text('Google Maps ↗')),
          if (!eat)
            OutlinedButton(onPressed: () => openUrl('https://www.redbus.in/'), child: const Text('redBus (bus back) ↗')),
        ]),
        gap(8),
        if (busy) Row(children: [spin(18), gap(10), mu('Looking within 5 km…')]),
        if (!busy && l.isEmpty)
          mu(PlaceFiles.on ? 'Nothing found within 5 km in the offline place data — try the links above.' : 'Use the links above to search.'),
        for (final x in l)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(eat ? Icons.restaurant_outlined : Icons.hotel_outlined, color: TG.mk),
            title: Text(x.$1.n, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: mu('${x.$2 < 1 ? '${(x.$2 * 1000).round()} m' : '${x.$2.toStringAsFixed(1)} km'} from ${e.n}'
                '${x.$1.c.isNotEmpty ? ' · ${x.$1.c.replaceAll('_', ' ')}' : ''}', size: 12),
            trailing: IconButton(
                tooltip: 'Search the web',
                onPressed: () => openUrl('https://www.google.com/search?q=${Uri.encodeComponent('${x.$1.n} ${x.$1.ar.isNotEmpty ? x.$1.ar : town}')}'),
                icon: const Icon(Icons.open_in_new, size: 18)),
            onTap: () {
              Navigator.of(context).maybePop();
              app.focusOn(x.$1.a, x.$1.o);
            },
          ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- 📋 ready-made trips
class TemplatesCard extends StatefulWidget {
  const TemplatesCard({super.key});
  @override
  State<TemplatesCard> createState() => _TemplatesCardState();
}

class _TemplatesCardState extends State<TemplatesCard> {
  List<TripTemplate>? l;

  @override
  void initState() {
    super.initState();
    Templates.list().then((v) {
      if (mounted) setState(() => l = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    final v = l;
    if (v == null || v.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Ready-made trips', style: TextStyle(fontSize: TS.xxl, fontWeight: FontWeight.w700)),
      mu('One tap loads a planned trip — change the dates and places as you like.', size: 12),
      gap(8),
      SizedBox(
        height: 118,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final t in v)
            Container(
              width: 210,
              margin: const EdgeInsets.only(right: 10, bottom: 4),
              child: Material(
                color: TG.card,
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => loadTemplate(context, t),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border.all(color: TG.bd)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
                      gap(4),
                      mu('${t.days} day${t.days > 1 ? 's' : ''} · ${t.places} places', size: 12),
                      if (t.about.isNotEmpty) mu(t.about, size: 11.5, maxLines: 2),
                    ]),
                  ),
                ),
              ),
            ),
        ]),
      ),
      gap(10),
    ]);
  }
}

Future<void> loadTemplate(BuildContext context, TripTemplate t) async {
  var from = today();
  final pick = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime.now().subtract(const Duration(days: 1)),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      helpText: 'When does “${t.title}” start?');
  if (pick == null) return;
  from = ymd(pick);
  final d = Templates.toTrip(t, from);
  final tt = app.mkTrip(d, dFrom: d.dFrom, dTo: d.dTo, draft: true);
  tt.title = t.title;
  app.openTrip(tt);
  app.toast('“${t.title}” loaded — tap Save on the trip bar to keep it. Set your start in the search bar for the road route.', ms: 7000);
}

/// Admin: save the trip on the map as a ready-made trip.
Future<void> saveAsTemplate(BuildContext context, Trip t) async {
  final title = TextEditingController(text: '${t.name.split(',').first} ${t.nDays} day${t.nDays > 1 ? 's' : ''}');
  final about = TextEditingController();
  await uiModal(context,
      title: 'Save as a ready-made trip',
      msg: 'Everyone sees it under Trip → Ready-made trips. Your start, dates and visited places are not shared.',
      body: Column(children: [
        TextField(controller: title, decoration: const InputDecoration(labelText: 'Title, e.g. Ooty 2 days')),
        gap(8),
        TextField(controller: about, maxLength: 300, decoration: const InputDecoration(labelText: 'About (optional)')),
      ]),
      ok: 'Save',
      busy: 'Saving…', action: () async {
    if (title.text.trim().isEmpty) return 'Give it a title.';
    if (!Net.online) return 'Saving needs internet.';
    await Templates.save(t, title.text.trim(), about.text.trim());
    return null;
  });
}

// ---------------------------------------------------------------- 📷 photo diary
void openPhotoDiary(BuildContext context, Trip t) {
  showAppSheet(useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => FractionallySizedBox(heightFactor: .85, child: _Diary(t))).whenComplete(() => showDiaryOnMap(t, false));
}

/// Diary photos as "P" markers on the map.
void showDiaryOnMap(Trip t, bool on) {
  MapExtras.i.set('photos', !on ? const [] : [for (final x in PhotoDiary.pinned(t)) XPt(x.$2, 'P', '#6d4c41', kind: 'photo:${x.$1['id']}')]);
}

class _Diary extends StatefulWidget {
  final Trip t;
  const _Diary(this.t);
  @override
  State<_Diary> createState() => _DiaryState();
}

class _DiaryState extends State<_Diary> {
  bool busy = false;

  @override
  void initState() {
    super.initState();
    showDiaryOnMap(widget.t, true);
  }

  void _saved() {
    final t = widget.t;
    if (t.draft) {
      app.toast('Save the trip (Save on the trip bar) to keep its photos');
    } else {
      app.saveTrip(t);
    }
    showDiaryOnMap(t, true);
    setState(() {});
  }

  Future<void> _add() async {
    setState(() => busy = true);
    try {
      final g = app.trk.pos != null ? LL(app.trk.pos!.a, app.trk.pos!.o) : (app.gpsPos != null ? app.gpsPos!.ll : null);
      final r = await PhotoDiary.pick(widget.t, here: g);
      if (r.$1 > 0) {
        app.toast('${r.$1} photo${r.$1 > 1 ? 's' : ''} added${r.$2 > 0 ? ' · ${r.$2} without a location (tap the pin button to place them where you are)' : ''}',
            ms: 6000);
      }
      _saved();
    } catch (e) {
      app.toast('Could not add the photos ($e)');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: ListView(children: [
        Row(children: [
          Icon(Icons.photo_library_outlined, color: TG.mk),
        gap(10),
        const Expanded(child: Text('Photo diary', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
          IconButton(tooltip: 'Close', onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close)),
        ]),
        mu('Photos from this trip, pinned where you took them (from the GPS the camera saves in each photo). '
            'They show on the map and as stops in your trip video.${DiaryStore.persistent ? '' : ' In the browser, photos are kept only while the page is open.'}',
            size: 12.5),
        gap(10),
        FilledButton.icon(onPressed: busy ? null : _add, icon: busy ? spin(16) : const Icon(Icons.add_photo_alternate_outlined), label: const Text('Add photos')),
        gap(10),
        if (t.photos.isEmpty) mu('No photos yet.'),
        for (final ph in t.photos.reversed)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              GestureDetector(
                onTap: () => showDialog(
                    context: context,
                    builder: (_) => Dialog(
                        insetPadding: const EdgeInsets.all(10),
                        child: InteractiveViewer(child: DiaryStore.image(toS(ph['path']), fit: BoxFit.contain)))),
                child: ClipRRect(borderRadius: BorderRadius.circular(10), child: DiaryStore.image(toS(ph['path']), w: 96, h: 72)),
              ),
              gap(10),
              Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextFormField(
                  initialValue: toS(ph['n']),
                  maxLength: 60,
                  decoration: const InputDecoration(hintText: 'Caption', counterText: ''),
                  onChanged: (v) => ph['n'] = v,
                  onEditingComplete: _saved,
                ),
                mu('${ftShort(toI(ph['t']))}${ph['lat'] == null ? ' · no location' : ''}', size: 11.5),
              ])),
              Column(children: [
                if (ph['lat'] != null)
                  IconButton(
                      tooltip: 'Show on map',
                      onPressed: () {
                        Navigator.of(context).maybePop();
                        showDiaryOnMap(t, true);
                        app.focusOn(toD(ph['lat']), toD(ph['lng']));
                      },
                      icon: const Icon(Icons.place_outlined))
                else
                  IconButton(
                      tooltip: 'Pin where I am now',
                      onPressed: () async {
                        final g = await app.getGps();
                        if (g == null) return;
                        ph['lat'] = g.lat;
                        ph['lng'] = g.lng;
                        _saved();
                      },
                      icon: const Icon(Icons.push_pin_outlined)),
                IconButton(
                    tooltip: 'Remove',
                    onPressed: () async {
                      await PhotoDiary.remove(t, ph);
                      _saved();
                    },
                    icon: Icon(Icons.delete_outline, color: TG.coral)),
              ]),
            ]),
          ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- day header extras: weather and start time
/// "🌧️ 29°/22° · 70% rain" for a trip day (centre of that day's places), or '' when not known.
String dayWeather(int d) {
  final a = app;
  final dt = a.dest;
  if (dt == null) return '';
  final f = parseYmd(dt.dFrom);
  if (f == null) return '';
  final date = f.add(Duration(days: d));
  final ps = a.order.where((o) => o.day == d).map((o) => o.p).toList();
  final la = ps.isEmpty ? dt.lat : ps.map((p) => p.a).reduce((x, y) => x + y) / ps.length;
  final lo = ps.isEmpty ? dt.lng : ps.map((p) => p.o).reduce((x, y) => x + y) / ps.length;
  final w = Weather.i.at(la, lo, ymd(date));
  if (w == null) return '';
  final wet = w.wet ? ps.where(DayPlan.outdoor).map((p) => p.n).take(2).toList() : const <String>[];
  return '${w.text}${wet.isNotEmpty ? ' · rain likely at ${wet.join(', ')}' : ''}';
}

/// When the day starts (the time plan counts from here).
Future<void> pickDayStart(BuildContext context) async {
  final m = DayPlan.startMin;
  final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60), helpText: 'Start each day at');
  if (t == null) return;
  DayPlan.startMin = t.hour * 60 + t.minute;
  app.notify();
}

/// When sightseeing ends each day: later places "don't fit" (Settings → Trip days).
Future<void> pickDayEnd(BuildContext context) async {
  final m = DayPlan.endMin;
  final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60), helpText: 'End each day at');
  if (t == null) return;
  final v = t.hour * 60 + t.minute;
  if (v <= DayPlan.startMin + 60) {
    app.toast('The day must end after it starts (${DayPlan.clock(DayPlan.startMin)})');
    return;
  }
  DayPlan.endMin = v;
  app.notify();
}

/// Text for the time plan of one place: "9:10 am – 10:40 am".
String slotText(Slot s) => '${DayPlan.clock(s.arrive)} – ${DayPlan.clock(s.leave)}';

bool get signedInAdmin => Auth.signedIn && Auth.sess?.admin == true;

/// After the trip: where the money went — who spent more / less than an equal share, on what, and on which
/// day — as simple bars (one colour; the names and amounts are written beside each bar).
class _SpendDashboard extends StatelessWidget {
  final Trip t;
  const _SpendDashboard(this.t);

  Widget _bars(String title, List<(String, double, String)> rows, {double? mark, String markLabel = ''}) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final mx = math.max(rows.map((r) => r.$2).reduce(math.max), mark ?? 0);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      if (mark != null) mu('The grey line is an equal share: ${Budget.rupees(mark)}$markLabel', size: 12),
      gap(6),
      for (final r in rows)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            SizedBox(
                width: 96,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(r.$1, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (r.$3.isNotEmpty) mu(r.$3, size: 11),
                ])),
            Expanded(
              child: LayoutBuilder(builder: (context, c) {
                final w = c.maxWidth;
                return SizedBox(
                  height: 16,
                  child: Stack(clipBehavior: Clip.none, children: [
                    Positioned.fill(
                        child: DecoratedBox(
                            decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(4)))),
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: mx > 0 ? math.max(3, w * r.$2 / mx) : 0,
                      child: DecoratedBox(
                          decoration: BoxDecoration(color: TG.rt, borderRadius: BorderRadius.circular(4))),
                    ),
                    if (mark != null && mx > 0)
                      Positioned(
                        left: (w * mark / mx - 1).clamp(0.0, w - 2),
                        top: -3,
                        bottom: -3,
                        width: 2,
                        child: ColoredBox(color: TG.mu),
                      ),
                  ]),
                );
              }),
            ),
            SizedBox(
                width: 78,
                child: Text(Budget.rupees(r.$2),
                    textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
        ),
      gap(14),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final sm = Spend.sums(t);
    final ppl = Spend.people(t);
    final n = math.max(1, ppl.length);
    final share = sm.total / n;
    // people, most spent first
    final who = [for (final p in {...ppl, ...sm.byWho.keys}) (p, sm.byWho[p] ?? 0.0)]..sort((a, b) => b.$2.compareTo(a.$2));
    String tag(int i) {
      if (who.length < 2) return '';
      if (i == 0) return 'spent most';
      if (i == who.length - 1) return 'spent least';
      return '';
    }

    // kinds: food as one bar (its meals written under it)
    final food = Spend.food.fold<double>(0, (a, c) => a + (sm.byCat[c] ?? 0));
    final kinds = <(String, double, String)>[
      for (final c in Spend.cats)
        if (!Spend.food.contains(c.id) && (sm.byCat[c.id] ?? 0) > 0) ('${c.emoji} ${c.label}', sm.byCat[c.id]!, ''),
      if (food > 0)
        ('🍴 Food', food,
            [for (final c in Spend.cats) if (Spend.food.contains(c.id) && (sm.byCat[c.id] ?? 0) > 0) c.label].join(' · ')),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    // days
    final nd = t.nDays;
    final days = List<double>.filled(nd, 0);
    for (final e in t.spend) {
      final d = toI(e['day']).clamp(0, nd - 1);
      days[d] += toD(e['amt']);
    }
    final st = Spend.settle(sm.byWho, ppl);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: TG.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: TG.bd)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.insights_outlined, color: TG.rt),
          gap(8),
          const Expanded(child: Text('Trip spending summary', style: TextStyle(fontSize: TS.l, fontWeight: FontWeight.w800))),
        ]),
        gap(8),
        Row(children: [
          Expanded(child: _stat('Total spent', Budget.rupees(sm.total))),
          gap(8),
          Expanded(child: _stat(n > 1 ? 'Each pays' : 'Per day', Budget.rupees(n > 1 ? share : sm.total / math.max(1, nd)))),
          gap(8),
          Expanded(child: _stat('Payments', '${t.spend.length}')),
        ]),
        gap(14),
        if (who.length > 1)
          _bars('Who spent more, who spent less',
              [for (var i = 0; i < who.length; i++) (who[i].$1 == 'Me' ? 'You' : who[i].$1, who[i].$2, tag(i))],
              mark: share, markLabel: ' each'),
        _bars('Spent on', kinds),
        if (nd > 1) _bars('By day', [for (var d = 0; d < nd; d++) ('Day ${d + 1}', days[d], '')]),
        if (n > 1) ...[
          const Text('Settle up (split equally)', style: TextStyle(fontWeight: FontWeight.w700)),
          gap(4),
          if (st.isEmpty) mu('Everyone has paid their share 👍'),
          for (final x in st)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text('${x.$1 == 'Me' ? 'You pay' : '${x.$1} pays'} ${x.$2 == 'Me' ? 'you' : x.$2}: ${Budget.rupees(x.$3)}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
        ],
      ]),
    );
  }

  Widget _stat(String l, String v) => Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
        decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(10)),
        child: Column(children: [
          Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: TS.l, fontWeight: FontWeight.w800)),
          mu(l, size: 11.5),
        ]),
      );
}

