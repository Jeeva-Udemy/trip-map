import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../core/util.dart';
import '../services/geocode.dart';
import '../services/map_style.dart';
import '../services/net.dart';
import 'ac_field.dart';
import 'common.dart';

/// What was chosen on the map: the point, its address, the town, and the name searched for (if any).
class PickedPlace {
  final LL at;
  final String address, town, name;
  const PickedPlace(this.at, {this.address = '', this.town = '', this.name = ''});
}

/// "15.5524, 73.7517" as copied from Google Maps.
LL? parseLatLng(String t) {
  final m = RegExp(r'^\s*\(?(-?\d{1,2}(?:\.\d+)?)\s*[, ]\s*(-?\d{1,3}(?:\.\d+)?)\)?\s*$').firstMatch(t);
  if (m == null) return null;
  final a = toD(m.group(1)), o = toD(m.group(2));
  return a.abs() <= 90 && o.abs() <= 180 ? LL(a, o) : null;
}

/// Choose an exact location like in the food delivery apps: the pin stays in the middle, the map moves under it,
/// and the address of the spot is shown at the bottom. Returns null when closed without choosing.
Future<PickedPlace?> pickOnMap(BuildContext context, {LL? start, String title = 'Choose location'}) =>
    Navigator.of(context).push<PickedPlace>(MaterialPageRoute(builder: (_) => MapPickerPage(start: start, title: title)));

class MapPickerPage extends StatefulWidget {
  final LL? start;
  final String title;
  const MapPickerPage({super.key, this.start, required this.title});
  @override
  State<MapPickerPage> createState() => _MapPickerPageState();
}

class _MapPickerPageState extends State<MapPickerPage> {
  final q = TextEditingController();
  late final String style = MapStyle.build(light: TG.light, google: false);
  late final CameraPosition first;
  MapLibreMapController? c;

  /// The point under the pin; null while the map is zoomed out too far to mean one exact spot.
  LL? at;
  String address = '', town = '', name = '';

  /// Where [name] was found: it is only kept while the pin stays around there.
  LL? nameAt;
  bool finding = false, locating = false;
  Timer? _t;
  int _seq = 0;

  static const _near = 13.0; // zoom from which a spot can be confirmed

  @override
  void initState() {
    super.initState();
    final s = widget.start ?? (app.gpsPos == null ? null : LL(app.gpsPos!.lat, app.gpsPos!.lng));
    first = s == null
        ? const CameraPosition(target: LatLng(22.5, 79), zoom: 3.8)
        : CameraPosition(target: LatLng(s.a, s.o), zoom: 16.5);
    if (s != null) _look(s);
  }

  @override
  void dispose() {
    _t?.cancel();
    q.dispose();
    super.dispose();
  }

  /// The map stopped moving: the address of the point under the pin.
  void _idle() {
    final cp = c?.cameraPosition;
    if (cp == null || !mounted) return;
    if (cp.zoom < _near) {
      _t?.cancel();
      _seq++;
      setState(() {
        at = null;
        finding = false;
      });
      return;
    }
    final p = LL(cp.target.latitude, cp.target.longitude);
    final o = at;
    if (o != null && havLL(o, p) < .003) return; // practically the same spot
    setState(() => _look(p));
  }

  void _look(LL p) {
    at = p;
    address = town = '';
    final n = nameAt;
    if (n != null && havLL(n, p) > .15) {
      name = '';
      nameAt = null;
    }
    finding = true;
    final seq = ++_seq;
    _t?.cancel();
    // a short wait: one look-up when the map has settled, not one per swipe
    _t = Timer(const Duration(milliseconds: 600), () async {
      final r = await Geo.reverse(p.a, p.o);
      if (!mounted || seq != _seq) return;
      setState(() {
        address = r?.address ?? '';
        town = r?.town ?? '';
        finding = false;
      });
    });
  }

  void _go(LL p, {double zoom = 17}) =>
      c?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(p.a, p.o), zoom));

  Future<void> _me() async {
    setState(() => locating = true);
    final g = await app.getGps(); // tells the user itself when it can't
    if (!mounted) return;
    setState(() => locating = false);
    if (g != null) _go(LL(g.lat, g.lng));
  }

  /// Typed and entered without choosing a suggestion: coordinates, or the best match.
  Future<void> _search() async {
    final t = q.text.trim();
    if (t.isEmpty) return;
    final p = parseLatLng(t);
    if (p != null) {
      _go(p);
      return;
    }
    try {
      final g = await Geo.geocode(t, null, app.gpsPos);
      if (mounted) _go(LL(g.lat, g.lng), zoom: 15);
    } catch (e) {
      app.toast(errMsg(e, 'Could not find “$t”.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = at;
    return Scaffold(
      // the keyboard covers the map instead of squeezing it (it is a native view)
      resizeToAvoidBottomInset: false,
      appBar: AppBar(title: Text(widget.title), backgroundColor: TG.bg),
      body: Column(children: [
        Expanded(
          child: Stack(children: [
            Positioned.fill(
              child: MapLibreMap(
                // like the main map (see map_view.dart), but as a texture view: two surface views on top of each
                // other can be drawn in the wrong order
                androidView: const AndroidMapView(
                  surface: AndroidMapSurface.textureView,
                  composition: AndroidComposition.hybridComposition,
                ),
                styleString: style,
                initialCameraPosition: first,
                trackCameraPosition: true,
                rotateGesturesEnabled: false,
                tiltGesturesEnabled: false,
                attributionButtonPosition: AttributionButtonPosition.bottomLeft,
                onMapCreated: (m) => c = m,
                onCameraIdle: _idle,
              ),
            ),
            // the pin: its tip is exactly the middle of the map
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 40),
                    child: Icon(Icons.place, size: 48, color: TG.coral, shadows: const [Shadow(blurRadius: 8, color: Colors.black38)]),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 12,
              right: 12,
              top: 10,
              child: Material(
                elevation: 4,
                color: TG.card,
                borderRadius: BorderRadius.circular(12),
                child: AcField(
                  ctrl: q,
                  hint: 'Search area, street or shop',
                  myLoc: false,
                  prefix: const Icon(Icons.search),
                  onPick: (e) {
                    if (!isFin(e.a) || !isFin(e.o)) {
                      _search();
                      return;
                    }
                    name = e.n;
                    nameAt = LL(e.a, e.o);
                    _go(LL(e.a, e.o));
                  },
                  onSubmit: _search,
                ),
              ),
            ),
            Positioned(
              right: 12,
              bottom: 14,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: TG.card, foregroundColor: TG.rt, elevation: 3),
                onPressed: locating ? null : _me,
                icon: locating ? spin(16) : const Icon(Icons.my_location, size: 18),
                label: const Text('Use my location'),
              ),
            ),
          ]),
        ),
        Material(
          color: TG.card,
          elevation: 8,
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + MediaQuery.viewPaddingOf(context).bottom),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              // a fixed height, so the map above doesn't change size with every address
              SizedBox(
                height: 78,
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(Icons.location_on_outlined, color: TG.coral),
                  gap(10),
                  Expanded(
                    child: p == null
                        ? mu('Search, or zoom in and move the map until the pin is on the exact spot.')
                        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            if (finding)
                              Row(children: [spin(), gap(8), mu('Finding the address…')])
                            else
                              Text(address.isNotEmpty ? address : 'No address found here. You can still use this spot.',
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: TS.body, fontWeight: FontWeight.w600)),
                            gap(2),
                            mu('${p.a.toStringAsFixed(5)}, ${p.o.toStringAsFixed(5)}${Net.online ? '' : ' · offline'}', size: TS.s),
                          ]),
                  ),
                ]),
              ),
              gap(8),
              FilledButton(
                onPressed: p == null || finding
                    ? null
                    : () => Navigator.of(context).pop(PickedPlace(p, address: address, town: town, name: name)),
                child: const Text('Confirm location'),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
