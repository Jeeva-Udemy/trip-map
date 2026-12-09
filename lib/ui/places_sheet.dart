import 'package:flutter/material.dart';

import '../core/util.dart';
import '../core/store.dart';
import '../services/net.dart';
import '../services/place_disk.dart';
import '../services/place_files.dart';
import 'common.dart';

String _mb(int b) => b < 1e6 ? '${(b / 1e3).round()} KB' : '${(b / 1e6).toStringAsFixed(b < 1e7 ? 1 : 0)} MB';

/// ⋯ → "📌 Offline place search": space used, download places for offline search, clear.
void openPlacesSheet(BuildContext context) {
  showModalBottomSheet(useSafeArea: true,
    context: context,
    isScrollControlled: true,
    backgroundColor: TG.card,
    builder: (_) => const FractionallySizedBox(heightFactor: .72, child: _PlacesSheet()),
  );
}

class _PlacesSheet extends StatefulWidget {
  const _PlacesSheet();
  @override
  State<_PlacesSheet> createState() => _PlacesSheetState();
}

class _PlacesSheetState extends State<_PlacesSheet> {
  (int, int)? used;
  bool ready = false, busy = false;
  String prog = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ok = await PlaceFiles.ensureManifest();
    final u = await PlaceFiles.used();
    if (!mounted) return;
    setState(() {
      ready = ok;
      used = u;
    });
  }

  Future<void> _download({double? lat, double? lng, double km = 100}) async {
    if (!Net.online) {
      app.toast('Downloading needs internet.');
      return;
    }
    setState(() {
      busy = true;
      prog = 'Starting…';
    });
    try {
      final n = await PlaceFiles.download(
          lat: lat,
          lng: lng,
          km: km,
          prog: (d, t) {
            if (mounted) setState(() => prog = 'Downloading areas: $d of $t');
          });
      app.toast('Done — $n areas saved. Place search now works here without internet.');
    } catch (e) {
      app.toast(errMsg(e, 'Download stopped. Check your internet and try again.'));
    }
    if (mounted) setState(() => busy = false);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final me = app.gpsPos;
    final d = app.dest;
    final u = used;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: ListView(children: [
        Row(children: [
          Icon(Icons.place_outlined, color: TG.mk),
        gap(10),
        const Expanded(child: Text('Offline place search', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
          IconButton(tooltip: 'Close', onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close)),
        ]),
        mu('Shops, colleges, grounds, temples and more are searched on your phone, with spelling mistakes allowed. '
            'The app downloads only the areas you search and keeps them for next time.'),
        gap(12),
        if (!PlaceFiles.on)
          mu('Not set up in this build yet (PLACES_URL is empty).')
        else if (!ready)
          mu(Net.online ? 'Loading…' : 'Connect to the internet once to set up offline place search.')
        else ...[
          Text('${_fmtN(PlaceFiles.placesTotal)} places available · data ${PlaceFiles.release}',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          gap(4),
          if (PlaceDisk.persistent && u != null)
            mu('On this phone: ${_mb(u.$1)}'
                '${u.$2 > 0 ? ' (${_mb(u.$2)} downloaded for offline use, kept)' : ''} · searched areas are kept up to ${PlaceFiles.capMb} MB, '
                'the least used are removed first.')
          else if (!PlaceDisk.persistent)
            mu('In the browser, areas are kept only while the page is open.'),
          gap(14),
          if (busy) ...[
            Row(children: [spin(18), gap(10), Expanded(child: Text(prog))]),
            gap(10),
          ],
          if (PlaceDisk.persistent) ...[
            const Text('Download for offline use', style: TextStyle(fontWeight: FontWeight.w700)),
            gap(6),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (me != null)
                OutlinedButton(
                    onPressed: busy ? null : () => _download(lat: me.lat, lng: me.lng, km: 100),
                    child: Text('Around me, 100 km (~${_mb(PlaceFiles.sizeAround(me.lat, me.lng, 100) ~/ 4)})')),
              if (d != null)
                OutlinedButton(
                    onPressed: busy ? null : () => _download(lat: d.lat, lng: d.lng, km: 60),
                    child: Text('Around ${d.name}, 60 km (~${_mb(PlaceFiles.sizeAround(d.lat, d.lng, 60) ~/ 4)})')),
              OutlinedButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final ok = await showDialog<bool>(
                              context: context,
                              builder: (c) => AlertDialog(
                                    title: const Text('Download the whole region?'),
                                    content: Text('About ${_mb(PlaceFiles.bytesTotal ~/ 4)} on your phone. Use Wi-Fi if you can.'),
                                    actions: [
                                      TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                                      FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Download')),
                                    ],
                                  ));
                          if (ok == true) _download();
                        },
                  child: Text('Whole region (~${_mb(PlaceFiles.bytesTotal ~/ 4)})')),
            ]),
            gap(14),
            const Text('Space for searched areas', style: TextStyle(fontWeight: FontWeight.w700)),
            DropdownButton<int>(
              value: const [25, 50, 100, 200].contains(PlaceFiles.capMb) ? PlaceFiles.capMb : 50,
              items: const [
                DropdownMenuItem(value: 25, child: Text('Up to 25 MB')),
                DropdownMenuItem(value: 50, child: Text('Up to 50 MB (default)')),
                DropdownMenuItem(value: 100, child: Text('Up to 100 MB')),
                DropdownMenuItem(value: 200, child: Text('Up to 200 MB')),
              ],
              onChanged: (v) {
                Store.lsSet('pfcap', v == 50 ? null : v);
                setState(() {});
              },
            ),
            gap(8),
            OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () async {
                      await PlaceFiles.clear();
                      app.toast('Offline place files removed from this phone');
                      _load();
                    },
              icon: const Icon(Icons.delete_outline),
              label: const Text('Clear all place files'),
            ),
          ],
          gap(14),
          mu(PlaceFiles.attribution.isNotEmpty ? PlaceFiles.attribution : 'Places © Overture Maps Foundation', size: 11),
        ],
      ]),
    );
  }

  static String _fmtN(int n) => n >= 1000000
      ? '${(n / 1e6).toStringAsFixed(1)} million'
      : n >= 1000
          ? '${(n / 1000).round()} thousand'
          : '$n';
}
