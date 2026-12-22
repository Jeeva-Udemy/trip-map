import 'package:flutter/material.dart';

import '../core/util.dart';
import '../core/validate.dart';
import '../services/auth.dart';
import '../services/backend.dart';
import '../services/map_places.dart';
import '../services/net.dart';
import '../services/places.dart';
import 'common.dart';
import 'map_picker.dart';
import 'suggest_page.dart' show bcats, cats;

/// Admin → Live places → Update: change a live tourist spot ([building] false) or shop / building.
/// [p] is the place as the admin list gives it. [onSaved] runs after a successful save.
void openEditPlace(BuildContext context, Map<String, dynamic> p, {required bool building, VoidCallback? onSaved}) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => EditPlacePage(p: p, building: building, onSaved: onSaved)));

/// Deletes a live place for good after asking. Returns true when it was deleted.
Future<bool> deleteLivePlace(BuildContext context, Map<String, dynamic> p, {required bool building}) async {
  final ok = await uiModal(context,
      title: 'Delete “${toS(p['name'])}”?',
      msg: building
          ? 'It is removed from the map and the search for everyone. This cannot be undone. (To hide it for a while instead, use “Hide from everyone”.)'
          : 'It is removed from the live places and from everyone’s trip search. Its suggestion stays in Reviewed. '
              'This cannot be undone. (To hide it for a while instead, use “Hide from everyone”.)',
      ok: 'Delete',
      danger: true,
      busy: 'Deleting…', action: () async {
    await Auth.withTok();
    await Backend.api(building ? 'mapPlaceDelete' : 'placeDelete', {'id': p['id']});
    return null;
  });
  if (ok) {
    if (!building) {
      Places.commT = 0;
      Places.community(force: true);
    }
    MapPlaces.i.refresh();
    app.toast('“${toS(p['name'])}” deleted');
  }
  return ok;
}

class EditPlacePage extends StatefulWidget {
  final Map<String, dynamic> p;
  final bool building;
  final VoidCallback? onSaved;
  const EditPlacePage({super.key, required this.p, required this.building, this.onSaved});
  @override
  State<EditPlacePage> createState() => _EditPlacePageState();
}

class _EditPlacePageState extends State<EditPlacePage> {
  Map<String, dynamic> get p => widget.p;
  bool get bld => widget.building;

  late final name = TextEditingController(text: toS(p['name']));
  late final desc = TextEditingController(text: toS(p['description']));
  late final fee = TextEditingController(text: toS(p['fee']));
  late final addr = TextEditingController(text: toS(p['address']));
  late final phone = TextEditingController(text: toS(p['phone']));
  late final web = TextEditingController(text: toS(p['website']));
  late final latC = TextEditingController(text: toD(p['lat']).toStringAsFixed(6));
  late final lngC = TextEditingController(text: toD(p['lng']).toStringAsFixed(6));
  late String cat = toS(p['category']);
  late String own = p['ownership'] == 'private' ? 'private' : 'public';
  late final time = TimeForm(toS(p['season']), toS(p['tod']), toS(p['tip']));
  bool saving = false;
  String msg = '';

  @override
  void dispose() {
    for (final c in [name, desc, fee, addr, phone, web, latC, lngC]) {
      c.dispose();
    }
    super.dispose();
  }

  LL? get _ll {
    final a = double.tryParse(latC.text.trim()), o = double.tryParse(lngC.text.trim());
    if (a == null || o == null || a.abs() > 90 || o.abs() > 180) return null;
    return LL(a, o);
  }

  Future<void> _pickMap() async {
    final r = await pickOnMap(context, start: _ll, title: 'Place location');
    if (r == null || !mounted) return;
    setState(() {
      latC.text = r.at.a.toStringAsFixed(6);
      lngC.text = r.at.o.toStringAsFixed(6);
      if (bld && addr.text.trim().isEmpty && r.address.isNotEmpty) addr.text = r.address;
    });
  }

  void _err(String m) => setState(() => msg = m);

  Future<void> _save() async {
    final ll = _ll;
    if (name.text.trim().isEmpty) return _err('Enter the name.');
    if (ll == null) return _err('Enter a valid latitude and longitude, or use “Pick on map”.');
    if (cat.isEmpty) return _err('Choose a category.');
    if (bld) {
      final pe = officePhoneErr(phone.text);
      if (pe.isNotEmpty) return _err(pe);
      final w = web.text.trim();
      if (w.isNotEmpty && !RegExp(r'^https?://\S+$', caseSensitive: false).hasMatch(w)) return _err('The website should start with https://');
    }
    if (!Net.online) return _err('You are offline. Saving needs internet.');
    setState(() {
      saving = true;
      msg = '';
    });
    try {
      await Auth.withTok();
      await Backend.api(bld ? 'mapPlaceUpdate' : 'placeUpdate', {
        'id': p['id'],
        'place': bld
            ? {
                'name': name.text.trim(),
                'category': cat,
                'address': addr.text.trim(),
                'phone': phone.text.trim(),
                'website': web.text.trim(),
                'lat': ll.a,
                'lng': ll.o,
              }
            : {
                'name': name.text.trim(),
                'category': cat,
                'description': desc.text.trim(),
                'lat': ll.a,
                'lng': ll.o,
                'fee': fee.text.trim(),
                'ownership': own,
                'season': time.season,
                'tod': time.tod,
                'tip': time.tip.text.trim(),
              },
      });
      if (!bld) {
        Places.commT = 0;
        Places.community(force: true);
      }
      MapPlaces.i.refresh();
      widget.onSaved?.call();
      app.toast('“${name.text.trim()}” updated');
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => msg = errMsg(e, 'Could not save. Please try again.'));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cl = bld ? bcats : cats;
    final catList = [...cl, if (cat.isNotEmpty && !cl.contains(cat)) cat];
    return Scaffold(
      appBar: AppBar(title: Text(bld ? 'Update shop / building' : 'Update tourist spot'), backgroundColor: TG.bg),
      body: ListView(padding: EdgeInsets.fromLTRB(14, 14, 14, 24 + MediaQuery.of(context).viewPadding.bottom), children: [
        TgCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: name, maxLength: 120, decoration: InputDecoration(labelText: bld ? 'Name' : 'Place name')),
            Row(children: [
              Expanded(
                  child: TextField(
                      controller: latC,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                      decoration: const InputDecoration(labelText: 'Latitude'))),
              gap(10),
              Expanded(
                  child: TextField(
                      controller: lngC,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                      decoration: const InputDecoration(labelText: 'Longitude'))),
            ]),
            TextButton.icon(onPressed: _pickMap, icon: const Icon(Icons.map_outlined, size: 18), label: const Text('Move on the map')),
            gap(6),
            DropdownButtonFormField<String>(
              initialValue: cat.isEmpty ? null : cat,
              decoration: const InputDecoration(labelText: 'Category'),
              hint: const Text('Choose a category…'),
              isExpanded: true,
              items: [for (final c in catList) DropdownMenuItem(value: c, child: Text(c))],
              onChanged: (v) => setState(() => cat = v ?? ''),
            ),
            gap(10),
            if (bld) ...[
              TextField(controller: addr, maxLines: 2, maxLength: 300, decoration: const InputDecoration(labelText: 'Address')),
              TextField(
                  controller: phone,
                  keyboardType: TextInputType.phone,
                  maxLength: 60,
                  decoration: const InputDecoration(labelText: 'Phone (optional)')),
              TextField(
                  controller: web,
                  keyboardType: TextInputType.url,
                  maxLength: 200,
                  decoration: const InputDecoration(labelText: 'Website (optional)', hintText: 'https://…')),
            ] else ...[
              DropdownButtonFormField<String>(
                initialValue: own,
                decoration: const InputDecoration(labelText: 'Property type'),
                isExpanded: true,
                items: const [
                  DropdownMenuItem(value: 'public', child: Text('Public property — government / open to all')),
                  DropdownMenuItem(value: 'private', child: Text('Private property — owned by a person or business')),
                ],
                onChanged: (v) => setState(() => own = v ?? 'public'),
              ),
              gap(10),
              TextField(
                  controller: desc,
                  minLines: 3,
                  maxLines: 10,
                  maxLength: 2000,
                  decoration: const InputDecoration(labelText: 'Description')),
              TextField(
                  controller: fee,
                  maxLength: 120,
                  decoration: const InputDecoration(labelText: 'Entry fee', hintText: 'e.g. Free, or ₹20 · kids ₹10 (empty if unknown)')),
              mu('Best time to visit'),
              gap(4),
              time.widget(),
            ],
          ]),
        ),
        if (msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(msg, style: const TextStyle(color: TG.bad))),
        gap(8),
        FilledButton.icon(onPressed: saving ? null : _save, icon: saving ? spin(16) : const Icon(Icons.check), label: const Text('Save changes')),
        gap(8),
        mu('Changes show for everyone straight away${bld ? '' : ' (trip search refreshes the places every few minutes)'}.', size: 12),
      ]),
    );
  }
}
