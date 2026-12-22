import 'package:flutter/material.dart';

import '../core/util.dart';
import '../core/validate.dart';
import '../services/auth.dart';
import '../services/backend.dart';
import '../services/geocode.dart';
import '../services/map_places.dart';
import '../services/net.dart';
import '../services/places.dart';
import 'common.dart';
import 'map_picker.dart';
import 'suggest_page.dart' show bcats, cats;

/// One Wikipedia article found for what the admin typed.
class WikiHit {
  final int id;
  final String title, desc, snippet, thumb;
  final double? lat, lng;
  const WikiHit(this.id, this.title, {this.desc = '', this.snippet = '', this.thumb = '', this.lat, this.lng});
  bool get hasLoc => lat != null && lng != null;
}

/// Wikipedia look-ups for the admin's "Add place".
class WikiLookup {
  static const _api = 'https://en.wikipedia.org/w/api.php?action=query&format=json&origin=*&redirects=1';
  static const _props = '&prop=coordinates|pageimages|description|extracts&exintro=1&explaintext=1&exsentences=2'
      '&exlimit=max&piprop=thumbnail&pithumbsize=240&colimit=max';

  static List<WikiHit> _hits(dynamic j, {LL? near}) {
    final pages = asMap(asMap(asMap(j)['query'])['pages']).values.map(asMap).toList();
    pages.sort((a, b) => toI(a['index'], 999).compareTo(toI(b['index'], 999)));
    final out = <WikiHit>[];
    for (final p in pages) {
      final co = asList(p['coordinates']);
      final c = co.isEmpty ? <String, dynamic>{} : asMap(co.first);
      out.add(WikiHit(toI(p['pageid']), toS(p['title']),
          desc: toS(p['description']),
          snippet: toS(p['extract']),
          thumb: toS(asMap(p['thumbnail'])['source']),
          lat: c['lat'] == null ? null : toD(c['lat']),
          lng: c['lon'] == null ? null : toD(c['lon'])));
    }
    if (near != null) {
      double d(WikiHit h) => h.hasLoc ? hav(near.a, near.o, h.lat!, h.lng!) : 1e9;
      out.sort((a, b) => d(a).compareTo(d(b)));
    }
    return out;
  }

  /// Articles matching a name (best first).
  static Future<List<WikiHit>> byName(String q) async {
    final j = await Net.getJson('$_api&generator=search&gsrlimit=8&gsrsearch=${Uri.encodeComponent(q)}$_props', ms: 15000);
    return _hits(j);
  }

  /// Articles about places within 5 km of a point (nearest first).
  static Future<List<WikiHit>> near(LL p) async {
    final j = await Net.getJson(
        '$_api&generator=geosearch&ggslimit=10&ggsradius=5000&ggscoord=${p.a.toStringAsFixed(6)}|${p.o.toStringAsFixed(6)}$_props',
        ms: 15000);
    return _hits(j, near: p);
  }

  /// The full introduction, a big photo and the categories of one article.
  static Future<({String text, String photo, List<String> cats, String desc, String url})> full(int id) async {
    final j = asMap(await Net.getJson(
        '$_api&pageids=$id&prop=extracts|pageimages|categories|description|info&inprop=url&exintro=1&explaintext=1'
        '&piprop=thumbnail&pithumbsize=800&cllimit=50&clshow=!hidden',
        ms: 15000));
    final p = asMap(asMap(asMap(j['query'])['pages'])['$id']);
    var t = toS(p['extract']).replaceAll(RegExp(r'\s*\n+\s*'), '\n\n').trim();
    // remove pronunciation brackets like "( listen)" and empty "()" left by stripped markup
    t = t.replaceAll(RegExp(r'\(\s*[;,]?\s*\)'), '').replaceAll(RegExp(r'  +'), ' ');
    if (t.length > 1900) {
      final cut = t.substring(0, 1900);
      final e = cut.lastIndexOf('. ');
      t = e > 400 ? cut.substring(0, e + 1) : cut;
    }
    return (
      text: t,
      photo: toS(asMap(p['thumbnail'])['source']),
      cats: [for (final c in asList(p['categories'])) toS(asMap(c)['title']).replaceFirst('Category:', '')],
      desc: toS(p['description']),
      url: toS(p['fullurl']),
    );
  }

  /// The closest category of the app for an article (by the words in its title, description and categories).
  static String guessCat(String all) {
    final s = all.toLowerCase();
    bool has(List<String> w) => w.any((x) => RegExp('\\b$x').hasMatch(s));
    if (has(['waterfall', 'falls\\b', 'cascade'])) return 'waterfall';
    if (has(['wildlife', 'sanctuary', 'national park', 'tiger reserve', 'reserve forest', 'forest', 'zoo', 'bird'])) return 'forest / wildlife';
    if (has(['view ?point', 'viewpoint', 'suicide point', 'sunset point', 'sunrise point'])) return 'viewpoint';
    if (has(['\\bdam\\b', 'reservoir', 'barrage', 'anicut'])) return 'dam';
    if (has(['lake', '\\bpond', 'tank\\b'])) return 'lake';
    if (has(['beach'])) return 'beach';
    if (has(['temple', 'kovil', 'koil', 'mandir', 'hindu', 'shrine', 'devasthanam', 'math\\b', 'mutt'])) return 'temple';
    if (has(['church', 'cathedral', 'basilica', 'chapel'])) return 'church';
    if (has(['mosque', 'masjid', 'dargah'])) return 'mosque';
    if (has(['museum', 'gallery'])) return 'museum';
    if (has(['fort', 'palace', 'heritage', 'monument', 'ruins', 'cave', 'archaeolog', 'tomb', 'memorial'])) return 'fort / heritage';
    if (has(['botanical', 'garden', '\\bpark\\b'])) return 'park / garden';
    if (has(['hill', 'mountain', 'peak', 'betta', 'malai', 'trek', 'ghat', 'pass\\b'])) return 'trek / hill';
    if (has(['boat'])) return 'boating';
    if (has(['restaurant', 'cuisine', 'food'])) return 'food spot';
    return '';
  }
}

void openAddPlace(BuildContext context, {VoidCallback? onAdded}) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => AddPlacePage(onAdded: onAdded)));

/// Admin: add a place to the live places by its name or its coordinates; the details come from Wikipedia.
class AddPlacePage extends StatefulWidget {
  final VoidCallback? onAdded;
  const AddPlacePage({super.key, this.onAdded});
  @override
  State<AddPlacePage> createState() => _AddPlacePageState();
}

class _AddPlacePageState extends State<AddPlacePage> {
  final qC = TextEditingController();
  final name = TextEditingController(), desc = TextEditingController(), latC = TextEditingController(), lngC = TextEditingController();
  String cat = '', own = 'public', photo = '', wikiUrl = '', address = '', msg = '';
  /// 'tourist': a tourist spot (live places, in trip plans; details from Wikipedia) ·
  /// 'building': a shop, office, clinic, house… (on the map and in search, like Google Maps)
  String kind = 'tourist';
  final addrC = TextEditingController(), phoneC = TextEditingController(), webC = TextEditingController();
  bool get bld => kind == 'building';

  void _setKind(String k) {
    if (k == kind) return;
    setState(() {
      kind = k;
      hits = [];
      chosen = null;
      photo = '';
      wikiUrl = '';
      msg = '';
      if (!(bld ? bcats : cats).contains(cat)) cat = '';
      if (bld && addrC.text.trim().isEmpty && address.isNotEmpty) addrC.text = address;
    });
  }
  final fee = FeeVal();
  final time = TimeForm();
  List<WikiHit> hits = [];
  bool finding = false, loadingHit = false, saving = false, searched = false;
  int? chosen;

  LL? get _ll {
    final a = double.tryParse(latC.text.trim()), o = double.tryParse(lngC.text.trim());
    if (a == null || o == null || a.abs() > 90 || o.abs() > 180) return null;
    return LL(a, o);
  }

  void _setLL(LL p) {
    latC.text = p.a.toStringAsFixed(6);
    lngC.text = p.o.toStringAsFixed(6);
  }

  Future<void> _address(LL p) async {
    var r = '';
    try {
      r = (await Geo.reverse(p.a, p.o))?.address ?? '';
    } catch (_) {}
    if (mounted && _ll == p) setState(() => address = r);
  }

  /// "Find": coordinates → the Wikipedia articles around that point; a name → the articles with that name.
  Future<void> _find() async {
    final q = qC.text.trim();
    FocusScope.of(context).unfocus();
    if (q.isEmpty) {
      setState(() => msg = 'Type a place name, or coordinates like 12.4385, 78.1306.');
      return;
    }
    if (!Net.online) {
      setState(() => msg = 'You are offline. Finding a place needs internet.');
      return;
    }
    setState(() {
      finding = true;
      searched = false;
      msg = '';
      hits = [];
      chosen = null;
    });
    try {
      final ll = parseLatLng(q);
      if (bld) {
        // shops / buildings are not on Wikipedia: the point (coordinates, or found on the map) and its address
        if (ll != null) {
          _setLL(ll);
          var adr = '';
          try {
            adr = (await Geo.reverse(ll.a, ll.o))?.address ?? '';
          } catch (_) {}
          address = adr;
          if (addrC.text.trim().isEmpty) addrC.text = adr;
        } else {
          if (name.text.trim().isEmpty) name.text = q;
          await _geocode(q);
          if (addrC.text.trim().isEmpty) addrC.text = address;
        }
        return;
      }
      if (ll != null) {
        _setLL(ll);
        _address(ll);
        hits = await WikiLookup.near(ll);
        // keep only articles close enough to be this point
        hits = hits.where((h) => h.hasLoc && hav(ll.a, ll.o, h.lat!, h.lng!) <= 5).toList();
        if (hits.isEmpty) msg = 'No Wikipedia article within 5 km of this point. Enter the name and details yourself below.';
      } else {
        hits = await WikiLookup.byName(q);
        if (name.text.trim().isEmpty) name.text = q;
        if (hits.isEmpty) {
          msg = 'Nothing on Wikipedia for “$q”. Finding its location on the map instead…';
          if (mounted) setState(() {});
          await _geocode(q);
        }
      }
    } catch (e) {
      msg = errMsg(e, 'Could not reach Wikipedia. Check your internet and try again.');
    } finally {
      if (mounted) {
        setState(() {
          finding = false;
          searched = true;
        });
      }
    }
  }

  Future<void> _geocode(String q) async {
    try {
      final r = await Geo.geocode(q, app.gpsPos, app.gpsPos);
      _setLL(LL(r.lat, r.lng));
      address = r.label;
      msg = 'Location found on the map: ${r.label}. Check it with “Check on map”, then fill in the details.';
    } catch (e) {
      msg = 'Could not find “$q” on the map either. Enter the coordinates, or use “Pick on map”.';
    }
  }

  /// An article was tapped: fill the form with its name, location, description, photo and category.
  Future<void> _use(int i) async {
    final h = hits[i];
    setState(() {
      chosen = i;
      loadingHit = true;
      msg = '';
    });
    try {
      final f = await WikiLookup.full(h.id);
      name.text = h.title.replaceFirst(RegExp(r'\s*\([^)]*\)$'), ''); // "Hogenakkal Falls (Tamil Nadu)" → without the brackets
      desc.text = f.text;
      photo = f.photo.isNotEmpty ? f.photo : h.thumb;
      wikiUrl = f.url;
      final g = WikiLookup.guessCat('${h.title} ${f.desc} ${f.cats.join(' ')} ${f.text.length > 300 ? f.text.substring(0, 300) : f.text}');
      if (g.isNotEmpty) cat = g;
      if (h.hasLoc) {
        // coordinates typed by the admin are kept (they are more exact than the article's)
        if (parseLatLng(qC.text.trim()) == null || _ll == null) _setLL(LL(h.lat!, h.lng!));
      } else if (_ll == null) {
        await _geocode(name.text);
      }
      final ll = _ll;
      if (ll != null) _address(ll);
    } catch (e) {
      msg = errMsg(e, 'Could not load this article. Try again.');
    } finally {
      if (mounted) setState(() => loadingHit = false);
    }
  }

  Future<void> _pickMap() async {
    final r = await pickOnMap(context, start: _ll ?? (app.gpsPos == null ? null : LL(app.gpsPos!.lat, app.gpsPos!.lng)), title: 'Place location');
    if (r == null || !mounted) return;
    setState(() {
      _setLL(r.at);
      address = r.address;
      if (name.text.trim().isEmpty && r.name.isNotEmpty) name.text = r.name;
    });
  }

  void _err(String m) => setState(() => msg = m);

  /// A shop / building straight onto the map.
  Future<void> _saveBuilding({bool force = false}) async {
    final ll = _ll;
    if (name.text.trim().isEmpty) return _err('Enter the name.');
    if (ll == null) return _err('Enter a valid latitude and longitude, or use “Pick on map”.');
    if (cat.isEmpty) return _err('Choose a category.');
    final pe = officePhoneErr(phoneC.text);
    if (pe.isNotEmpty) return _err(pe);
    final w = webC.text.trim();
    if (w.isNotEmpty && !RegExp(r'^https?://\S+$', caseSensitive: false).hasMatch(w)) return _err('The website should start with https://');
    if (!Net.online) return _err('You are offline. Adding a place needs internet.');
    setState(() {
      saving = true;
      msg = '';
    });
    try {
      await Auth.withTok();
      final r = await Backend.api('adminAddMapPlace', {
        'force': force,
        'place': {
          'name': name.text.trim(),
          'category': cat,
          'address': addrC.text.trim(),
          'phone': phoneC.text.trim(),
          'website': w,
          'lat': ll.a,
          'lng': ll.o,
        },
      });
      final dup = asMap(r['dup']);
      if (dup.isNotEmpty) {
        if (!mounted) return;
        setState(() => saving = false);
        final m = (toD(dup['km']) * 1000).round();
        if (await uiConfirm(context, 'Already on the map?', '“${toS(dup['name'])}” is already on the map $m m from here. Add this one anyway?',
            'Add anyway')) {
          _saveBuilding(force: true);
        }
        return;
      }
      MapPlaces.i.refresh();
      widget.onAdded?.call();
      app.toast('“${name.text.trim()}” added — it is on the map for everyone now.', ms: 5000);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => msg = errMsg(e, 'Could not add the place. Please try again.'));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _save({bool force = false}) async {
    if (bld) return _saveBuilding(force: force);
    final ll = _ll, f = fee.val;
    if (name.text.trim().isEmpty) return _err('Enter the place name.');
    if (ll == null) return _err('Enter a valid latitude and longitude, or use “Pick on map”.');
    if (cat.isEmpty) return _err('Choose a category.');
    if (f == null) return _err('Enter the entry fee amount, or choose “Not sure”.');
    if (!Net.online) return _err('You are offline. Adding a place needs internet.');
    setState(() {
      saving = true;
      msg = '';
    });
    try {
      await Auth.withTok();
      final r = await Backend.api('adminAddPlace', {
        'force': force,
        'place': {
          'name': name.text.trim(),
          'category': cat,
          'description': desc.text.trim(),
          'lat': ll.a,
          'lng': ll.o,
          'fee': f,
          'ownership': own,
          'season': time.season,
          'tod': time.tod,
          'tip': time.tip.text.trim(),
        },
      });
      final dup = asMap(r['dup']);
      if (dup.isNotEmpty) {
        if (!mounted) return;
        setState(() => saving = false);
        final km = toD(dup['km']);
        if (await uiConfirm(context, 'Already a live place?',
            '“${toS(dup['name'])}” is already live ${km < 1 ? '${(km * 1000).round()} m' : '${km.toStringAsFixed(1)} km'} from here. Add this one anyway?',
            'Add anyway')) {
          _save(force: true);
        }
        return;
      }
      Places.commT = 0;
      Places.community(force: true);
      MapPlaces.i.refresh(); // its name on the map at the next camera stop
      widget.onAdded?.call();
      app.toast('“${name.text.trim()}” added — it is live for everyone now.', ms: 5000);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => msg = errMsg(e, 'Could not add the place. Please try again.'));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    for (final c in [qC, name, desc, latC, lngC, addrC, phoneC, webC]) {
      c.dispose();
    }
    super.dispose();
  }

  Widget _hit(int i) {
    final h = hits[i];
    final ll = parseLatLng(qC.text.trim());
    final km = ll != null && h.hasLoc ? hav(ll.a, ll.o, h.lat!, h.lng!) : null;
    final on = chosen == i;
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: on ? TG.soft : TG.card,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14), side: BorderSide(color: on ? TG.mk : TG.bd, width: on ? 2 : 1)),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: loadingHit ? null : () => _use(i),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: h.thumb.isEmpty
                  ? Container(width: 64, height: 64, color: TG.soft, child: Icon(Icons.image_not_supported_outlined, color: TG.mu))
                  : netImg(h.thumb, w: 64, h: 64),
            ),
            gap(10),
            Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(h.title, style: const TextStyle(fontWeight: FontWeight.w700)),
              if (h.desc.isNotEmpty) mu(h.desc, size: 12, maxLines: 1),
              if (h.snippet.isNotEmpty) mu(h.snippet, size: 12, maxLines: 2),
              gap(2),
              mu(
                  km != null
                      ? '${km < 1 ? '${(km * 1000).round()} m' : '${km.toStringAsFixed(1)} km'} from your point'
                      : (h.hasLoc ? '${h.lat!.toStringAsFixed(4)}, ${h.lng!.toStringAsFixed(4)}' : 'No coordinates on Wikipedia'),
                  size: 12),
            ])),
            if (on && loadingHit) Padding(padding: const EdgeInsets.only(left: 6, top: 4), child: spin(16)),
            if (on && !loadingHit) Icon(Icons.check_circle, color: TG.mk),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ll = _ll;
    final showForm = searched || chosen != null || ll != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Add a place'), backgroundColor: TG.bg),
      body: ListView(padding: EdgeInsets.fromLTRB(14, 14, 14, 24 + MediaQuery.of(context).viewPadding.bottom), children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'tourist', icon: Icon(Icons.landscape_outlined), label: Text('Tourist spot')),
            ButtonSegment(value: 'building', icon: Icon(Icons.storefront_outlined), label: Text('Shop / building')),
          ],
          selected: {kind},
          onSelectionChanged: (v) => _setKind(v.first),
        ),
        gap(6),
        mu(bld
            ? 'Shown on the map (when zoomed in) and found in search, like in Google Maps. Not added to trip plans.'
            : 'Added to the live tourist places and to trip plans. Details come from Wikipedia.',
            size: 12),
        gap(10),
        TgCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            mu('Place name or coordinates'),
            gap(6),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: qC,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _find(),
                  decoration: InputDecoration(
                      hintText: bld ? 'e.g. Sri Balaji Medicals, Harur  or  12.0512, 78.4803' : 'e.g. Hogenakkal Falls  or  12.1199, 77.7766',
                      prefixIcon: const Icon(Icons.search)),
                ),
              ),
              gap(8),
              FilledButton(onPressed: finding ? null : _find, child: finding ? spin(16) : const Text('Find')),
            ]),
            gap(6),
            mu(
                bld
                    ? 'The spot is found on the map and its address filled in. Coordinates can be copied from Google Maps (long-press a spot).'
                    : 'Details are looked up on Wikipedia. Coordinates can be copied from Google Maps (long-press a spot).',
                size: 12),
            gap(4),
            TextButton.icon(onPressed: _pickMap, icon: const Icon(Icons.add_location_alt_outlined), label: const Text('Pick on map instead')),
          ]),
        ),
        if (finding) const Skel(3),
        if (hits.isNotEmpty) ...[
          gap(4),
          Text(chosen == null ? 'Tap the matching Wikipedia article' : 'From Wikipedia',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          gap(8),
          for (var i = 0; i < hits.length; i++) _hit(i),
        ],
        if (msg.isNotEmpty && !saving)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(msg, style: TextStyle(color: msg.startsWith('Location found') ? TG.mu : TG.bad))),
        if (showForm && !finding)
          TgCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (photo.isNotEmpty) ...[
                ClipRRect(borderRadius: BorderRadius.circular(12), child: netImg(photo, h: 180, w: double.infinity)),
                gap(10),
              ],
              TextField(controller: name, maxLength: 120, decoration: InputDecoration(labelText: bld ? 'Name' : 'Place name')),
              Row(children: [
                Expanded(
                    child: TextField(
                        controller: latC,
                        onChanged: (_) => setState(() {}),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                        decoration: const InputDecoration(labelText: 'Latitude'))),
                gap(10),
                Expanded(
                    child: TextField(
                        controller: lngC,
                        onChanged: (_) => setState(() {}),
                        keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                        decoration: const InputDecoration(labelText: 'Longitude'))),
              ]),
              if (address.isNotEmpty && !bld) Padding(padding: const EdgeInsets.only(top: 6), child: mu(address, size: 12, maxLines: 2)),
              Wrap(spacing: 8, children: [
                TextButton.icon(
                    onPressed: _pickMap, icon: const Icon(Icons.map_outlined, size: 18), label: Text(ll == null ? 'Pick on map' : 'Check on map')),
                if (wikiUrl.isNotEmpty)
                  TextButton.icon(
                      onPressed: () => openUrl(wikiUrl), icon: const Icon(Icons.open_in_new, size: 18), label: const Text('Wikipedia page')),
              ]),
              gap(6),
              DropdownButtonFormField<String>(
                key: ValueKey('cat$kind$cat'),
                initialValue: cat.isEmpty ? null : cat,
                decoration: InputDecoration(labelText: 'Category', helperText: chosen != null && cat.isNotEmpty ? 'Guessed from Wikipedia — change it if wrong' : null),
                hint: const Text('Choose a category…'),
                items: [for (final c in bld ? bcats : cats) DropdownMenuItem(value: c, child: Text(c))],
                onChanged: (v) => setState(() => cat = v ?? ''),
              ),
              gap(10),
              if (bld) ...[
                TextField(
                    controller: addrC,
                    maxLines: 2,
                    maxLength: 300,
                    decoration: const InputDecoration(labelText: 'Address', hintText: 'Door no., street, area, town')),
                TextField(
                    controller: phoneC,
                    keyboardType: TextInputType.phone,
                    maxLength: 60,
                    decoration: const InputDecoration(labelText: 'Phone (optional)')),
                TextField(
                    controller: webC,
                    keyboardType: TextInputType.url,
                    maxLength: 200,
                    decoration: const InputDecoration(labelText: 'Website (optional)', hintText: 'https://…')),
                if (ll != null)
                  TextButton.icon(
                      onPressed: () => openUrl(osmEditUrl(ll.a, ll.o)),
                      icon: const Icon(Icons.public, size: 18),
                      label: const Text('Also add it to OpenStreetMap (other map apps, and this map’s labels)')),
              ],
              if (!bld) ...[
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
                  decoration: const InputDecoration(labelText: 'Description', hintText: 'What is special here, how to reach, tips…')),
              mu('Entry fee'),
              FeeBox(fee),
              gap(10),
              mu('Best time to visit (optional)'),
              gap(4),
              time.widget(),
              ],
            ]),
          ),
        if (showForm && !finding) ...[
          gap(6),
          FilledButton.icon(
            onPressed: saving || loadingHit ? null : _save,
            icon: saving ? spin(16) : const Icon(Icons.check),
            label: Text(bld ? 'Add to the map' : 'Add to live places'),
          ),
          gap(8),
          mu(
              bld
                  ? 'It is shown on the map for everyone straight away (no review needed).'
                  : 'The place goes live for everyone straight away (no review needed). Photos in the place details come from Wikipedia.',
              size: 12),
        ],
      ]),
    );
  }
}
