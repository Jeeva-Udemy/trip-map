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

  /// GPS fixes every 5 m while navigating (turns, re-routing), every 25 m otherwise (tracking a trip / showing
  /// where you are) — far fewer wake-ups and map redraws when nobody needs metre-level updates.
  static int filter(bool navigating) => navigating ? 5 : 25;

  static LocationSettings settings({required bool navigating}) {
    final bg = navigating && enabled;
    final df = filter(navigating);
    if (kIsWeb) return LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: df);
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return AndroidSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: df,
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
          accuracy: navigating ? LocationAccuracy.bestForNavigation : LocationAccuracy.best,
          distanceFilter: df,
          activityType: ActivityType.automotiveNavigation,
          pauseLocationUpdatesAutomatically: false,
          showBackgroundLocationIndicator: bg,
          allowBackgroundLocationUpdates: bg,
        );
      default:
        return LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: df);
    }
  }

  /// Sharing your location with friends while the app is not tracking: a fix every ~30 s / 40 m (light on the
  /// battery). With [background] it keeps going with the screen off (Android: a "Sharing your location"
  /// notification; iOS: the blue location bar), so the road is recorded even where there is no signal.
  static LocationSettings shareSettings({required bool background}) {
    if (kIsWeb) return const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 40);
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 40,
          intervalDuration: const Duration(seconds: 30),
          foregroundNotificationConfig: background
              ? const ForegroundNotificationConfig(
                  notificationTitle: 'Sharing your location with friends',
                  notificationText: 'Your group sees where you are. Without signal, your road is sent when the network is back.',
                  notificationChannelName: 'Location sharing',
                  enableWakeLock: false,
                  setOngoing: true,
                )
              : null,
        );
      case TargetPlatform.iOS:
        return AppleSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 40,
          activityType: ActivityType.otherNavigation,
          pauseLocationUpdatesAutomatically: false,
          showBackgroundLocationIndicator: background,
          allowBackgroundLocationUpdates: background,
        );
      default:
        return const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 40);
    }
  }
}
