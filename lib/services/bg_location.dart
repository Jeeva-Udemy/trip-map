import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../core/store.dart';

/// Location settings for GPS tracking / navigation.
///
/// Navigating with "Keep navigating in the background" on (the default):
///  - Android: a foreground service with a notification keeps the GPS, re-routing and spoken directions going
///    with the screen off or another app open (permissions are added by tool/setup_platforms.sh);
///  - iOS: background location updates (the blue bar at the top), UIBackgroundModes=location in Info.plist.
class BgLocation {
  static bool get enabled => Store.ls('bgNav') != 'off';
  static set enabled(bool v) => Store.lsSet('bgNav', v ? null : 'off');

  static LocationSettings settings({required bool navigating}) {
    final bg = navigating && enabled;
    if (kIsWeb) return const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 0);
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return AndroidSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: 0,
          intervalDuration: const Duration(seconds: 1),
          foregroundNotificationConfig: bg
              ? const ForegroundNotificationConfig(
                  notificationTitle: 'Tour Guide is navigating',
                  notificationText: 'Directions continue in the background. Tap to open.',
                  notificationChannelName: 'Navigation',
                  enableWakeLock: true,
                  setOngoing: true,
                )
              : null,
        );
      case TargetPlatform.iOS:
        return AppleSettings(
          accuracy: LocationAccuracy.bestForNavigation,
          distanceFilter: 0,
          activityType: ActivityType.automotiveNavigation,
          pauseLocationUpdatesAutomatically: false,
          showBackgroundLocationIndicator: bg,
          allowBackgroundLocationUpdates: bg,
        );
      default:
        return const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 0);
    }
  }
}
