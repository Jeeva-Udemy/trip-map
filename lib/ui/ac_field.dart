import 'dart:async';

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/util.dart';
import '../services/autocomplete.dart';
import '../services/google_map.dart';
import '../services/net.dart';
import '../services/picks.dart';
import '../services/place_files.dart';
import 'common.dart';
import 'google_ui.dart';

/// A text field with instant, typo-tolerant place suggestions (like Google Maps).
class AcField extends StatefulWidget {
  final TextEditingController ctrl;
  final String hint;
  final void Function(AcE e)? onPick;
  final VoidCallback? onSubmit;
  final ValueChanged<String>? onChanged;
  final Widget? prefix;

  /// Show "📍 Your live location" at the top of the suggestions.
  final bool myLoc;

  /// Also ask Google (admins, while the Google map is on). Only for the boxes on the map itself.
  final bool google;
  const AcField(
      {super.key,
      required this.ctrl,
      required this.hint,
      this.onPick,
      this.onSubmit,
      this.onChanged,
      this.prefix,
      this.myLoc = true,
      this.google = false});
  @override
  State<AcField> createState() => _AcFieldState();
}

class _AcFieldState extends State<AcField> {
  final _focus = FocusNode();
  final _link = LayerLink();
  OverlayEntry? _ov;
  List<AcItem> _items = [];
  bool _loading = false;
  int _seq = 0;
  Timer? _t;

  // Google's suggestions, and the id that joins one search's typing and the place opened after it (billed together)
  List<GSug> _g = [];
  Timer? _gt;
  String _gs = '', _gMsg = '';

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (_focus.hasFocus) {
        _update();
      } else {
        Timer(const Duration(milliseconds: 150), _close);
      }
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    _gt?.cancel();
    _close();
    _focus.dispose();
    super.dispose();
  }

  void _close() {
    _ov?.remove();
    _ov = null;
  }

  /// The "Your live location" row: when the box is empty, or you start typing "my", "current", "live"…
  bool get _showMe {
    if (!widget.myLoc) return false;
    final q = widget.ctrl.text.trim().toLowerCase();
    if (q.isEmpty) return true;
    return ['my location', 'current location', 'live location', 'your location', 'here', 'gps']
        .any((w) => w.startsWith(q) || q.startsWith(w));
  }

  Future<void> _pickMe() async {
    _close();
    _focus.unfocus();
    final old = widget.ctrl.text;
    widget.ctrl.text = 'My location';
    widget.onChanged?.call('My location');
    // use the live GPS position while tracking, otherwise get a fresh fix
    final t = app.trk.pos;
    final g = t != null ? (app.gpsPos = Pt('My location', t.a, t.o)) : await app.getGps();
    if (!mounted) return;
    if (g == null) {
      widget.ctrl.text = old == 'My location' ? '' : old;
      widget.onChanged?.call(widget.ctrl.text);
      return; // getGps already told the user why
    }
    app.notify();
    widget.onPick?.call(AcE('My location', const [], 'Your live location', g.lat, g.lng, 'me'));
  }

  void _update() {
    final q = widget.ctrl.text.trim();
    final seq = ++_seq;
    _t?.cancel();
    _google(q, seq);
    if (q.isEmpty) {
      _items = AC.recent();
      _loading = false;
      _show();
      return;
    }
    final me = app.gpsPos;
    final loc = AC.local(q, me);
    _items = loc;
    final cached = AC.cachedRemote(q);
    if (cached != null && cached.isNotEmpty) _items = AC.merge(loc, cached);
    // offline: the place files already on the phone are still searched
    final go = q.length >= 3 && (Net.online || PlaceFiles.on);
    _loading = go && loc.length < 6;
    _show();
    if (!go) return;
    _t = Timer(const Duration(milliseconds: 120), () async {
      try {
        final w = await AC.fetch(q, app.gpsPos);
        if (seq != _seq || !mounted) return;
        _items = AC.merge(AC.local(q, app.gpsPos), w);
      } catch (_) {}
      if (seq != _seq || !mounted) return;
      _loading = false;
      _show();
    });
  }

  void _google(String q, int seq) {
    _gt?.cancel();
    _gMsg = '';
    if (!widget.google || !GMap.on || q.length < 3) {
      _g = [];
      return;
    }
    // (a longer wait than the app's own search: every request counts)
    _gt = Timer(const Duration(milliseconds: 450), () async {
      if (_gs.isEmpty) _gs = newId();
      try {
        final l = await GMap.suggest(q, _gs, lat: app.gpsPos?.lat, lng: app.gpsPos?.lng);
        if (seq != _seq || !mounted) return;
        _g = l;
        _show();
      } catch (e) {
        if (seq != _seq || !mounted) return;
        _g = []; // the app's own suggestions are still there
        _gMsg = errMsg(e, ''); // (e.g. the API isn't switched on yet: only admins get here)
        if (_gMsg.isNotEmpty) _show();
      }
    });
  }

  void _pickGoogle(GSug s) {
    final id = _gs;
    _gs = ''; // the next search is a new one
    _g = [];
    _close();
    _focus.unfocus();
    openGooglePlace(context, s, id, onUse: () {
      if (!mounted) return;
      // only the name goes on: the app's own search finds the place
      final area = s.sub.split(',').first.trim();
      final t = area.isEmpty || area == 'India' || s.n.contains(area) ? s.n : '${s.n}, $area';
      widget.ctrl.text = t;
      widget.onChanged?.call(t);
      widget.onPick?.call(AcE(t, const [], '', double.nan, double.nan, 'web'));
    });
  }

  void _pick(AcItem x) {
    // typed words → the place tapped: shared so others typing the same (or misspelt) words find it first
    if (const {'web', 'pf', 'pick'}.contains(x.e.k)) Picks.save(widget.ctrl.text, x.e.n, x.e.sub, x.e.a, x.e.o);
    AC.use(x.e);
    widget.ctrl.text = x.e.n;
    widget.onChanged?.call(x.e.n);
    _close();
    _focus.unfocus();
    widget.onPick?.call(x.e);
  }

  void _show() {
    if (!_focus.hasFocus || (_items.isEmpty && _g.isEmpty && _gMsg.isEmpty && !_loading && !_showMe)) {
      _close();
      return;
    }
    final box = context.findRenderObject() as RenderBox?;
    final w = box?.size.width ?? 300;
    final q = widget.ctrl.text.trim();
    final me = app.gpsPos;
    _ov?.remove();
    _ov = OverlayEntry(
      builder: (_) => Positioned(
        width: w < 280 ? 280 : w,
        child: CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          offset: Offset(0, (box?.size.height ?? 44) + 4),
          child: Material(
            elevation: 10,
            color: TG.card,
            borderRadius: BorderRadius.circular(14),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: ListView(padding: const EdgeInsets.symmetric(vertical: 6), shrinkWrap: true, children: [
                if (_showMe)
                  InkWell(
                    onTap: _pickMe,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(children: [
                        const Icon(Icons.my_location, size: 18, color: TG.rt),
                        gap(10),
                        Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Text('Your live location', style: TextStyle(fontWeight: FontWeight.w700, color: TG.rt)),
                          mu('Uses GPS', size: 12),
                        ])),
                      ]),
                    ),
                  ),
                if (q.isEmpty && _items.isNotEmpty)
                  Padding(padding: const EdgeInsets.fromLTRB(14, 4, 14, 4), child: mu('Recent', size: 12)),
                for (final x in _items)
                  InkWell(
                    onTap: () => _pick(x),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                      child: Row(children: [
                        Icon(const {
                              'rec': Icons.history,
                              'sea': Icons.star_outline,
                              'gz': Icons.location_on_outlined,
                              'st': Icons.map_outlined,
                              'reg': Icons.map_outlined,
                              'db': Icons.landscape_outlined,
                              'web': Icons.search,
                              'pf': Icons.place_outlined,
                              'pick': Icons.thumb_up_outlined,
                            }[x.e.k] ??
                            Icons.location_on_outlined,
                            size: 20,
                            color: TG.mu),
                        gap(10),
                        Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          _hi(x.e.n, q),
                          if (x.e.sub.isNotEmpty) mu(x.e.sub, size: 12, maxLines: 1),
                        ])),
                        if (me != null && isFin(x.e.a))
                          mu(() {
                            final km = hav(me.lat, me.lng, x.e.a, x.e.o);
                            return '${km < 10 ? km.toStringAsFixed(1) : km.round()} km';
                          }(), size: 12),
                      ]),
                    ),
                  ),
                if ((_g.isNotEmpty || _gMsg.isNotEmpty) && GMap.on) ...[
                  Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 2), child: Align(alignment: Alignment.centerLeft, child: googleMark())),
                  if (_gMsg.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(14, 2, 14, 8), child: mu(_gMsg, size: 12)),
                  for (final s in _g)
                    InkWell(
                      onTap: () => _pickGoogle(s),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        child: Row(children: [
                          Icon(Icons.travel_explore, size: 20, color: TG.mu),
                          gap(10),
                          Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            _hi(s.n, q),
                            if (s.sub.isNotEmpty) mu(s.sub, size: 12, maxLines: 1),
                          ])),
                        ]),
                      ),
                    ),
                ],
                if (_loading)
                  Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(children: [spin(14), gap(8), mu('Finding more places…', size: 12)])),
              ]),
            ),
          ),
        ),
      ),
    );
    Overlay.of(context).insert(_ov!);
  }

  Widget _hi(String n, String q) {
    final nn = acNorm(n), qq = acNorm(q);
    if (qq.isNotEmpty && nn.startsWith(qq) && n.length >= qq.length) {
      return Text.rich(TextSpan(children: [
        TextSpan(text: n.substring(0, qq.length), style: const TextStyle(fontWeight: FontWeight.w700)),
        TextSpan(text: n.substring(qq.length)),
      ]));
    }
    return Text(n);
  }

  @override
  Widget build(BuildContext context) => CompositedTransformTarget(
        link: _link,
        child: TextField(
          controller: widget.ctrl,
          focusNode: _focus,
          textInputAction: TextInputAction.go,
          decoration: InputDecoration(hintText: widget.hint, prefixIcon: widget.prefix),
          onChanged: (v) {
            widget.onChanged?.call(v);
            _update();
          },
          onSubmitted: (_) {
            _close();
            widget.onSubmit?.call();
          },
        ),
      );
}
