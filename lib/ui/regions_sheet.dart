import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../core/store.dart';
import '../core/util.dart';
import '../services/net.dart';
import '../services/offline_tiles.dart';
import '../services/place_files.dart';
import 'common.dart';

String _mb(int b) => b < 1e6 ? '${(b / 1e3).round()} KB' : '${(b / 1e6).toStringAsFixed(b < 1e7 ? 1 : 0)} MB';

/// Whole states to download for offline use: south, west, north, east.
const regionBoxes = <String, (double, double, double, double)>{
  'Tamil Nadu': (8.0, 76.2, 13.6, 80.4),
  'Kerala': (8.2, 74.8, 12.8, 77.5),
  'Karnataka': (11.5, 74.0, 18.5, 78.6),
  'Andhra Pradesh': (12.6, 76.7, 19.95, 84.8),
  'Telangana': (15.8, 77.2, 19.95, 81.35),
  'Puducherry': (10.8, 79.6, 12.1, 79.9),
  'Goa': (14.85, 73.65, 15.85, 74.35),
  'Maharashtra': (15.6, 72.6, 22.1, 80.9),
  'Gujarat': (20.1, 68.1, 24.7, 74.5),
  'Rajasthan': (23.0, 69.5, 30.2, 78.3),
  'Madhya Pradesh': (21.0, 74.0, 26.9, 82.8),
  'Delhi NCR': (28.2, 76.8, 28.9, 77.5),
  'Uttar Pradesh': (23.8, 77.0, 30.4, 84.7),
  'Uttarakhand': (28.7, 77.5, 31.5, 81.1),
  'Himachal Pradesh': (30.4, 75.6, 33.3, 79.0),
  'Punjab': (29.5, 73.8, 32.6, 77.0),
  'Jammu, Kashmir & Ladakh': (32.3, 73.3, 37.1, 80.4),
  'West Bengal': (21.5, 85.8, 27.3, 89.9),
  'Odisha': (17.8, 81.4, 22.6, 87.5),
  'Bihar': (24.3, 83.3, 27.6, 88.3),
  'Assam & North-East': (22.0, 89.7, 29.5, 97.5),
};

/// Saved regions older than a month are downloaded again on Wi-Fi, in the background (one at a time), so the
/// offline map has new roads and places too. The map seen online is always the latest (updated every week).
/// Waits a minute after the app starts, and checks at most once a day.
Future<void> autoRefreshRegions() async {
  if (kIsWeb) return;
  final last = toI(Store.ls('regAuto'));
  if (nowMs() - last < 86400000) return;
  await Future.delayed(const Duration(minutes: 1));
  if (!Net.online || !await Net.onWifi()) return;
  Store.lsSet('regAuto', nowMs());
  final info = await OfflineTiles.regionInfo();
  for (final e in info.entries) {
    final b = regionBoxes[e.key];
    if (b == null || nowMs() - e.value.$1 < 30 * 86400000) continue;
    if (!Net.online || !await Net.onWifi()) return;
    final ok = await OfflineTiles.saveRegion(e.key, b.$1, b.$2, b.$3, b.$4, TG.light, e.value.$2, (_) {});
    if (ok) app.toast('The offline map of ${e.key} was updated with the latest roads and places', ms: 5000);
  }
}

/// ⋯ → "🗺️ Download regions": the map and the place search of a whole state, with size, progress and delete.
void openRegions(BuildContext context) {
  showAppSheet(useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => const FractionallySizedBox(heightFactor: .88, child: _Regions()));
}

class _Regions extends StatefulWidget {
  const _Regions();
  @override
  State<_Regions> createState() => _RegionsState();
}

class _RegionsState extends State<_Regions> {
  Map<String, int> have = {};
  final Map<String, (int, int)> placeState = {};
  String busy = '', prog = '';
  int zoom = 11;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await PlaceFiles.ensureManifest();
    final h = await OfflineTiles.regions();
    for (final r in regionBoxes.entries) {
      final b = r.value;
      placeState[r.key] = await PlaceFiles.boxState(b.$1, b.$2, b.$3, b.$4);
    }
    if (mounted) setState(() => have = h);
  }

  Future<void> _get(String name) async {
    if (!Net.online) {
      app.toast('Downloading needs internet. Use Wi-Fi if you can.');
      return;
    }
    final b = regionBoxes[name]!;
    setState(() {
      busy = name;
      prog = 'Map: starting…';
    });
    final ok = await OfflineTiles.saveRegion(name, b.$1, b.$2, b.$3, b.$4, TG.light, zoom, (p) {
      if (mounted) setState(() => prog = 'Map: $p%');
    });
    var n = 0;
    if (PlaceFiles.on) {
      try {
        n = await PlaceFiles.downloadBox(b.$1, b.$2, b.$3, b.$4, prog: (d, t) {
          if (mounted) setState(() => prog = 'Place search: $d of $t areas');
        });
      } catch (_) {}
    }
    app.toast(ok ? '$name saved for offline use${n > 0 ? ' (map + place search)' : ''}' : 'The map of $name did not finish downloading. Try again on Wi-Fi.',
        ms: 6000);
    if (mounted) setState(() => busy = '');
    _load();
  }

  Future<void> _del(String name) async {
    final b = regionBoxes[name]!;
    if (!await uiConfirm(context, 'Delete $name?', 'Its offline map and place search are removed from this phone.', 'Delete', danger: true)) return;
    setState(() => busy = name);
    await OfflineTiles.deleteRegion(name);
    await PlaceFiles.removeBox(b.$1, b.$2, b.$3, b.$4);
    if (mounted) setState(() => busy = '');
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: ListView(children: [
        Row(children: [
          Icon(Icons.map_outlined, color: TG.mk),
        gap(10),
        const Expanded(child: Text('Download map regions', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
          IconButton(tooltip: 'Close', onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.close)),
        ]),
        mu('Save the map (and the place search, where available) of a whole state, to use with no signal. '
            'Saved trips also keep their own detailed map with “Save this trip offline” in Settings.'),
        gap(8),
        if (kIsWeb)
          mu('Downloading regions works in the Android and iOS app (browsers can\'t keep maps offline).')
        else ...[
          Row(children: [
            mu('Map detail'),
            gap(10),
            DropdownButton<int>(
              value: zoom,
              items: const [
                DropdownMenuItem(value: 10, child: Text('Roads & towns (small)')),
                DropdownMenuItem(value: 11, child: Text('More roads (default)')),
                DropdownMenuItem(value: 12, child: Text('Village roads (large)')),
              ],
              onChanged: busy.isNotEmpty ? null : (v) => setState(() => zoom = v ?? 11),
            ),
          ]),
          gap(6),
          for (final r in regionBoxes.entries)
            Builder(builder: (_) {
              final b = r.value;
              final mapB = OfflineTiles.sizeOf(b.$1, b.$2, b.$3, b.$4, zoom);
              final plB = PlaceFiles.sizeInBox(b.$1, b.$2, b.$3, b.$4) ~/ 4;
              final saved = have[r.key];
              final ps = placeState[r.key];
              final working = busy == r.key;
              return Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: TG.bd, width: .5))),
                child: Row(children: [
                  Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(r.key, style: const TextStyle(fontWeight: FontWeight.w700)),
                    mu(
                        working
                            ? prog
                            : saved != null
                                ? 'Saved${dayMonOf(saved)}${ps != null && ps.$2 > 0 ? ' · place search ${ps.$1} of ${ps.$2} areas' : ''}'
                                : '~${_mb(mapB + plB)}${plB > 0 ? ' (map ${_mb(mapB)} + places ${_mb(plB)})' : ''}',
                        size: 12),
                  ])),
                  if (working)
                    spin(18)
                  else if (saved != null) ...[
                    IconButton(tooltip: 'Update', onPressed: busy.isNotEmpty ? null : () => _get(r.key), icon: const Icon(Icons.refresh)),
                    IconButton(
                        tooltip: 'Delete',
                        onPressed: busy.isNotEmpty ? null : () => _del(r.key),
                        icon: Icon(Icons.delete_outline, color: TG.coral)),
                  ] else
                    OutlinedButton(onPressed: busy.isNotEmpty ? null : () => _get(r.key), child: const Text('Download')),
                ]),
              );
            }),
        ],
      ]),
    );
  }

  static String dayMonOf(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return ' on ${d.day}/${d.month}/${d.year}';
  }
}
