import 'dart:math' show Point;

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'config.dart';
import 'offline.dart';
import 'places.dart';
import 'routing.dart';

class MapPage extends StatefulWidget {
  const MapPage({super.key});

  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> {
  static const _src = 'places';
  static const _clusterLayer = 'place-clusters';
  static const _countLayer = 'place-cluster-count';
  static const _pointLayer = 'place-points';
  static const _routeSrc = 'route';
  static const _routeLayer = 'route-line';

  final _store = PlaceStore();
  final _searchCtrl = TextEditingController();
  MapLibreMapController? _map;
  bool _dataReady = false;
  bool _styleReady = false;
  bool _layersAdded = false;
  List<Place> _results = const [];
  LatLng? _myLocation;
  String? _routeInfo;
  double? _downloadProgress;

  @override
  void initState() {
    super.initState();
    _store.load().then((_) {
      if (!mounted) return;
      setState(() => _dataReady = true);
      _addLayers();
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  // ---------- map setup ----------

  void _onMapCreated(MapLibreMapController c) => _map = c;

  void _onStyleLoaded() {
    _styleReady = true;
    _layersAdded = false; // style (re)loaded, layers must be added again
    _addLayers();
  }

  Future<void> _addLayers() async {
    final map = _map;
    if (map == null || !_dataReady || !_styleReady || _layersAdded) return;
    _layersAdded = true;

    await map.addSource(
      _src,
      GeojsonSourceProperties(
        data: _store.geojson,
        cluster: true,
        clusterRadius: 50,
        clusterMaxZoom: 11,
      ),
    );

    await map.addCircleLayer(
      _src,
      _clusterLayer,
      CircleLayerProperties(
        circleColor: [
          'step', ['get', 'point_count'],
          '#26a69a', 50, '#ffa726', 300, '#ef5350',
        ],
        circleRadius: [
          'step', ['get', 'point_count'],
          16, 50, 22, 300, 30,
        ],
        circleOpacity: 0.85,
        circleStrokeWidth: 2,
        circleStrokeColor: '#ffffff',
      ),
      filter: ['has', 'point_count'],
    );

    await map.addSymbolLayer(
      _src,
      _countLayer,
      SymbolLayerProperties(
        textField: ['get', 'point_count_abbreviated'],
        textFont: AppConfig.labelFont,
        textSize: 12,
        textColor: '#ffffff',
        textAllowOverlap: true,
      ),
      filter: ['has', 'point_count'],
    );

    await map.addCircleLayer(
      _src,
      _pointLayer,
      CircleLayerProperties(
        circleColor: '#00796b',
        circleRadius: 7,
        circleStrokeWidth: 2,
        circleStrokeColor: '#ffffff',
      ),
      filter: ['!', ['has', 'point_count']],
    );

    await map.addSource(
      _routeSrc,
      GeojsonSourceProperties(
        data: {'type': 'FeatureCollection', 'features': []},
      ),
    );
    await map.addLineLayer(
      _routeSrc,
      _routeLayer,
      LineLayerProperties(
        lineColor: '#1565c0',
        lineWidth: 5,
        lineJoin: 'round',
        lineCap: 'round',
      ),
      belowLayerId: _clusterLayer,
    );
  }

  // ---------- interaction ----------

  Future<void> _onMapClick(Point<double> point, LatLng latLng) async {
    final map = _map;
    if (map == null || !_layersAdded) return;
    final features = await map.queryRenderedFeatures(
      point,
      [_pointLayer, _clusterLayer],
      null,
    );
    if (features.isEmpty) return;
    final f = features.first as Map;
    final props = (f['properties'] ?? {}) as Map;
    final coords = (f['geometry']?['coordinates'] ?? [latLng.longitude, latLng.latitude]) as List;
    final target = LatLng(
      (coords[1] as num).toDouble(),
      (coords[0] as num).toDouble(),
    );

    if (props.containsKey('point_count')) {
      final zoom = map.cameraPosition?.zoom ?? AppConfig.startZoom;
      await map.animateCamera(CameraUpdate.newLatLngZoom(target, zoom + 2));
    } else {
      _showPlace(Place.fromProps(props, target.latitude, target.longitude));
    }
  }

  void _flyTo(Place p) {
    FocusScope.of(context).unfocus();
    setState(() => _results = const []);
    _map?.animateCamera(
      CameraUpdate.newLatLngZoom(LatLng(p.lat, p.lng), 14),
    );
    _showPlace(p);
  }

  void _showPlace(Place p) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(p.name, style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text([p.region, p.state].where((s) => s.isNotEmpty).join(', ')),
            if (p.category.isNotEmpty) ...[
              const SizedBox(height: 8),
              Chip(label: Text(p.category)),
            ],
            const SizedBox(height: 12),
            Wrap(spacing: 12, runSpacing: 8, children: [
              FilledButton.icon(
                icon: const Icon(Icons.directions_car),
                label: const Text('Route here'),
                onPressed: () {
                  Navigator.pop(ctx);
                  _routeTo(p);
                },
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.open_in_new),
                label: const Text('Google Maps'),
                onPressed: () => launchUrl(
                  Uri.parse(
                    'https://www.google.com/maps/search/?api=1&query=${p.lat},${p.lng}',
                  ),
                  mode: LaunchMode.externalApplication,
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  // ---------- location & routing ----------

  Future<LatLng?> _getMyLocation() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _toast('Please turn on location');
        return null;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        _toast('Location permission denied');
        return null;
      }
      final pos = await Geolocator.getCurrentPosition();
      final here = LatLng(pos.latitude, pos.longitude);
      setState(() => _myLocation = here);
      return here;
    } catch (e) {
      _toast('Could not get location: $e');
      return null;
    }
  }

  Future<void> _goToMyLocation() async {
    final here = await _getMyLocation();
    if (here != null) {
      await _map?.animateCamera(CameraUpdate.newLatLngZoom(here, 13));
    }
  }

  Future<void> _routeTo(Place p) async {
    final from = _myLocation ?? await _getMyLocation();
    if (from == null) return;
    _toast('Finding road route…');
    try {
      final r = await fetchRoute(from, LatLng(p.lat, p.lng));
      await _map?.setGeoJsonSource(_routeSrc, {
        'type': 'FeatureCollection',
        'features': [
          {'type': 'Feature', 'geometry': r.geometry, 'properties': {}},
        ],
      });
      final h = r.durationMin ~/ 60, m = (r.durationMin % 60).round();
      setState(() => _routeInfo =
          '${p.name}: ${r.distanceKm.toStringAsFixed(1)} km · ${h > 0 ? '${h}h ' : ''}${m}min');
      await _map?.animateCamera(CameraUpdate.newLatLngBounds(
        _boundsOf([from, LatLng(p.lat, p.lng)]),
        left: 60, top: 160, right: 60, bottom: 120,
      ));
    } catch (e) {
      _toast('$e');
    }
  }

  Future<void> _clearRoute() async {
    await _map?.setGeoJsonSource(
        _routeSrc, {'type': 'FeatureCollection', 'features': []});
    setState(() => _routeInfo = null);
  }

  LatLngBounds _boundsOf(List<LatLng> pts) {
    double minLat = 90, maxLat = -90, minLng = 180, maxLng = -180;
    for (final p in pts) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }
    return LatLngBounds(
      southwest: LatLng(minLat, minLng),
      northeast: LatLng(maxLat, maxLng),
    );
  }

  // ---------- offline ----------

  Future<void> _downloadArea() async {
    final map = _map;
    if (map == null) return;
    setState(() => _downloadProgress = 0);
    try {
      await downloadVisibleArea(
        map,
        onProgress: (v) {
          if (mounted) setState(() => _downloadProgress = v);
        },
        onDone: () {
          if (!mounted) return;
          setState(() => _downloadProgress = null);
          _toast('Area saved for offline use');
        },
        onFailed: (msg) {
          if (!mounted) return;
          setState(() => _downloadProgress = null);
          _toast(msg);
        },
      );
    } catch (e) {
      setState(() => _downloadProgress = null);
      _toast('Download failed: $e');
    }
  }

  Future<void> _offlineMenu() async {
    final count = await offlineRegionCount();
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.download),
            title: const Text('Download visible area'),
            subtitle: const Text('Zoom in to your trip area first'),
            onTap: () {
              Navigator.pop(ctx);
              _downloadArea();
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: Text('Delete offline areas ($count saved)'),
            onTap: () async {
              Navigator.pop(ctx);
              await deleteAllOfflineRegions();
              _toast('Offline areas deleted');
            },
          ),
        ]),
      ),
    );
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(children: [
        MapLibreMap(
          styleString: AppConfig.mapStyle,
          initialCameraPosition: const CameraPosition(
            target: LatLng(AppConfig.startLat, AppConfig.startLng),
            zoom: AppConfig.startZoom,
          ),
          onMapCreated: _onMapCreated,
          onStyleLoadedCallback: _onStyleLoaded,
          onMapClick: _onMapClick,
          trackCameraPosition: true,
          myLocationEnabled: _myLocation != null,
          compassEnabled: true,
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(children: [
              Material(
                elevation: 4,
                borderRadius: BorderRadius.circular(28),
                child: TextField(
                  controller: _searchCtrl,
                  decoration: InputDecoration(
                    hintText: _dataReady
                        ? 'Search ${_store.places.length} places…'
                        : 'Loading places…',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _searchCtrl.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _results = const []);
                            },
                          ),
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  enabled: _dataReady,
                  onChanged: (q) => setState(() => _results = _store.search(q)),
                ),
              ),
              if (_results.isNotEmpty)
                Flexible(
                  child: Card(
                    margin: const EdgeInsets.only(top: 6),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: _results.length,
                      itemBuilder: (_, i) {
                        final p = _results[i];
                        return ListTile(
                          dense: true,
                          title: Text(p.name),
                          subtitle: Text('${p.region}, ${p.state} · ${p.category}'),
                          onTap: () => _flyTo(p),
                        );
                      },
                    ),
                  ),
                ),
              if (_routeInfo != null)
                Card(
                  margin: const EdgeInsets.only(top: 6),
                  child: ListTile(
                    dense: true,
                    leading: const Icon(Icons.route),
                    title: Text(_routeInfo!),
                    trailing: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: _clearRoute,
                    ),
                  ),
                ),
              if (_downloadProgress != null)
                Card(
                  margin: const EdgeInsets.only(top: 6),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(children: [
                      Text('Downloading offline map '
                          '${(_downloadProgress! * 100).toStringAsFixed(0)}%'),
                      const SizedBox(height: 6),
                      LinearProgressIndicator(value: _downloadProgress),
                    ]),
                  ),
                ),
            ]),
          ),
        ),
      ]),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (offlineSupported) ...[
            FloatingActionButton.small(
              heroTag: 'offline',
              tooltip: 'Offline maps',
              onPressed: _offlineMenu,
              child: const Icon(Icons.download_for_offline),
            ),
            const SizedBox(height: 12),
          ],
          FloatingActionButton(
            heroTag: 'me',
            tooltip: 'My location',
            onPressed: _goToMyLocation,
            child: const Icon(Icons.my_location),
          ),
        ],
      ),
    );
  }
}
