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
  showModalBottomSheet(useSafeArea: true,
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
        mu('Track what everyone actually paid during the trip in Friends → your group → Expenses.', size: 12),
      ]),
    );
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
  showModalBottomSheet(useSafeArea: true,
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
  showModalBottomSheet(useSafeArea: true,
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

/// Text for the time plan of one place: "9:10 am – 10:40 am".
String slotText(Slot s) => '${DayPlan.clock(s.arrive)} – ${DayPlan.clock(s.leave)}';

bool get signedInAdmin => Auth.signedIn && Auth.sess?.admin == true;
