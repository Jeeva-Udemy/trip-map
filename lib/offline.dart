import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:maplibre_gl/maplibre_gl.dart';

import 'config.dart';

/// Offline maps work on Android and iOS only (not on the web).
bool get offlineSupported => !kIsWeb;

/// Downloads the area currently on screen for offline use.
Future<void> downloadVisibleArea(
  MapLibreMapController controller, {
  required void Function(double progress) onProgress,
  required void Function() onDone,
  required void Function(String message) onFailed,
}) async {
  if (!offlineSupported) return;
  final bounds = await controller.getVisibleRegion();
  final definition = OfflineRegionDefinition(
    bounds: bounds,
    minZoom: 6.0,
    maxZoom: 14.0,
    mapStyleUrl: AppConfig.mapStyle,
    includeIdeographs: false,
  );
  await downloadOfflineRegion(
    definition,
    metadata: {'name': 'Area ${DateTime.now().toIso8601String()}'},
    onEvent: (DownloadRegionStatus status) {
      if (status is InProgress) {
        final total = status.requiredResourceCount;
        onProgress(total > 0 ? status.completedResourceCount / total : 0.0);
      } else if (status is Success) {
        onDone();
      } else {
        onFailed('Download failed');
      }
    },
  );
}

Future<int> offlineRegionCount() async =>
    offlineSupported ? (await getListOfRegions()).length : 0;

Future<void> deleteAllOfflineRegions() async {
  if (!offlineSupported) return;
  for (final r in await getListOfRegions()) {
    await deleteOfflineRegion(r.id);
  }
}
