import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import 'package:package_info_plus/package_info_plus.dart';

import 'core/config.dart';
import 'core/log.dart';
import 'services/auth.dart';
import 'services/backend.dart';
import 'services/autocomplete.dart';
import 'services/friends.dart';
import 'services/live_share.dart';
import 'services/net.dart';
import 'services/place_files.dart';
import 'services/voice.dart';
import 'core/store.dart';
import 'ui/admin_tab.dart';
import 'ui/app_select.dart';
import 'ui/common.dart';
import 'ui/help_sheet.dart';
import 'ui/history_tab.dart';
import 'ui/login_page.dart';
import 'ui/map_tab.dart';
import 'ui/regions_sheet.dart';
import 'ui/services_ui.dart';
import 'ui/trip_tab.dart';
import 'ui/trip_video_sheet.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // A part of the screen that fails to draw shows as a see-through grey box in the APK, with no clue why.
  // Show a small card with the error instead, so a screenshot tells us what broke.
  ErrorWidget.builder = (d) => Material(
        color: const Color(0xFF3B0D0D),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Text('⚠ ${d.exceptionAsString()}'.split('\n').take(4).join('\n'),
              maxLines: 6, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 11)),
        ),
      );
  Log.install(backend: Backend.burl, token: () => Auth.tokValid() ? Backend.token?.call() : null, device: devInfoSafe);
  try {
    final pi = await PackageInfo.fromPlatform();
    AppInfo.version = '${pi.version}+${pi.buildNumber}';
  } catch (_) {}
  await Store.init();
  await Net.init();
  Auth.init();
  Net.refreshPass(); // app pass for the TomTom proxy and private photos (renewed by itself)
  AC.refreshNames();
  PlaceFiles.ensureManifest(); // offline place search: the list of areas (refreshed once a day)
  // photos saved for offline use go into the image cache
  app.precacheUrl = (u) async {
    try {
      await DefaultCacheManager().downloadFile(u);
    } catch (_) {}
  };
  runApp(const TourGuideApp());
}

class TourGuideApp extends StatefulWidget {
  const TourGuideApp({super.key});
  @override
  State<TourGuideApp> createState() => _TourGuideAppState();
}

class _TourGuideAppState extends State<TourGuideApp> with WidgetsBindingObserver {
  final toastKey = GlobalKey<ToastHostState>();

  /// Appearance "System": follow the phone when it switches between light and dark.
  @override
  void didChangePlatformBrightness() {
    if (TG.mode == 'system') {
      themeRev.value++;
      app.notify();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // frames that take very long go into the app log (sent with Help & support messages)
    SchedulerBinding.instance.addTimingsCallback((ts) {
      for (final t in ts) {
        if (t.totalSpan.inMilliseconds > 700) {
          Log.add('slow frame: ${t.totalSpan.inMilliseconds} ms (build ${t.buildDuration.inMilliseconds}, raster ${t.rasterDuration.inMilliseconds})');
        }
      }
    });
    app.toastFn = (m, {btn, fn, ms = 4000}) => toastKey.currentState?.show(m, btn: btn, fn: fn, ms: ms);
    app.askFn = permPopup;
    app.passFn = passPopup;
    Net.onToast = (m) => app.toast(m, ms: 6000);
    Voice.i.onTip = (m) => app.toast(m, ms: 7000);
    // the live-trip link sends where you are (and the time left while navigating)
    LiveShare.i.source = () {
      final t = app.trk;
      final p = t.pos;
      if (!t.on || p == null) return null;
      return (lat: p.a, lng: p.o, h: p.h, spd: t.spd, eta: app.navOn && t.remMin.isFinite ? t.remMin : null);
    };
    Net.onlineChanges.addListener(() {
      if (Net.online) {
        if (Auth.signedIn) {
          app.sync();
          app.flushQueue();
          Future.delayed(const Duration(milliseconds: 1500), app.flushSup);
        }
        if (app.dest != null) {
          app.notify();
        } else {
          app.say('Back online.');
        }
      } else {
        app.say('You are offline. Saved maps, saved routes and GPS tracking still work.');
      }
    });
    final s = Auth.sess;
    if (s != null && (s.guest || s.uid.isNotEmpty)) {
      app.enterApp();
    } else {
      app.loginShown = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      app.initRegion();
      Friends.i.resume(); // keep sharing your location if it was left on
      LiveShare.i.resume(); // and the live-trip link, until it ends
      autoRefreshRegions(); // offline maps older than a month: downloaded again on Wi-Fi
      if (!Net.online) app.say('You are offline. Open a saved trip from the Trip tab.');
    });
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: themeRev,
        builder: (_, __, ___) => MaterialApp(
          title: 'Tour Guide',
          debugShowCheckedModeBanner: false,
          navigatorKey: navKey,
          theme: buildTheme(),
          builder: (context, child) => ToastHost(key: toastKey, child: child ?? const SizedBox.shrink()),
          home: const Shell(),
        ),
      );
}

/// Tabs: Map · Trip · History · Admin (admins only).
/// Phones: a bottom bar. Wide screens (tablet, desktop browser): a navigation rail on the left.
class Shell extends StatelessWidget {
  const Shell({super.key});

  @override
  Widget build(BuildContext context) => AppSelect(
        // the shell (tabs, bottom bar) changes only with these, not on every key press / GPS fix
        select: (a) => (a.loginShown, a.curTab, a.navOn, Auth.sess?.admin == true && Auth.signedIn),
        builder: (context, _) {
          if (app.loginShown) return const LoginPage();
          final admin = Auth.sess?.admin == true && Auth.signedIn;
          final tabs = ['map', 'trip', 'hist', if (admin) 'admin'];
          var idx = tabs.indexOf(app.curTab);
          if (idx < 0) idx = 0;
          final wide = isWide(context);
          // full-screen navigation hides the tabs, like Google Maps
          final showTabs = !(app.navOn && idx == 0);
          const items = [
            (Icons.map_outlined, Icons.map, 'Map'),
            (Icons.luggage_outlined, Icons.luggage, 'Trip'),
            (Icons.history, Icons.history, 'History'),
            (Icons.verified_user_outlined, Icons.verified_user, 'Admin'),
          ];
          final shown = items.take(tabs.length).toList();
          final pages = Stack(fit: StackFit.expand, children: [
            Positioned.fill(
              child: IgnorePointer(
                ignoring: idx != 0,
                child: ExcludeSemantics(excluding: idx != 0, child: TickerMode(enabled: idx == 0, child: const MapTab())),
              ),
            ),
            Positioned.fill(
              child: Offstage(
                offstage: idx == 0,
                child: TickerMode(
                  enabled: idx != 0,
                  child: Material(
                    color: TG.bg,
                    child: _KbPad(
                      child: IndexedStack(index: idx == 0 ? 0 : idx - 1, children: [
                        const SafeArea(child: TripTab()),
                        const SafeArea(child: HistoryTab()),
                        if (admin) const SafeArea(child: AdminTab()),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
            // "Making trip video 42%" / "Trip video ready" while the video screen is closed
            const VideoJobPill(),
            const LoaderOverlay(),
          ]);
          return Scaffold(
            // The keyboard must not resize the page: the map is a native view, and resizing it on every
            // frame of the keyboard animation made it flicker. The other tabs move up by the keyboard instead.
            resizeToAvoidBottomInset: false,
            // The map is a native (platform) view. Hiding it inside an IndexedStack makes Android
            // show a stale frame (Trip tab showed the map, History showed Trip). So the map stays on
            // screen underneath, and the other tabs are drawn as an opaque page on top of it.
            // The rail and divider keep their places in the Row (an empty box on phones), so turning the
            // tablet never rebuilds the map.
            // phones: the pages directly, exactly as before the redesign (the native map view is sensitive to
            // what it sits in); wide screens: a navigation rail on the left
            body: !wide
                ? pages
                : Row(children: [
                    if (showTabs)
                      SafeArea(
                        right: false,
                        child: NavigationRail(
                          selectedIndex: idx,
                          labelType: NavigationRailLabelType.all,
                          onDestinationSelected: (i) => app.go(tabs[i]),
                          destinations: [
                            for (final d in shown)
                              NavigationRailDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: Text(d.$3)),
                          ],
                        ),
                      ),
                    if (showTabs) VerticalDivider(width: 1, color: TG.bd),
                    Expanded(child: pages),
                  ]),
            bottomNavigationBar: wide || !showTabs
                ? null
                : NavigationBar(
                    selectedIndex: idx,
                    height: 64,
                    onDestinationSelected: (i) => app.go(tabs[i]),
                    destinations: [
                      for (final d in shown) NavigationDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: d.$3),
                    ],
                  ),
          );
        },
      );
}

/// Moves the Trip / History / Admin pages up by the keyboard (the page itself is not resized, see Shell).
class _KbPad extends StatelessWidget {
  final Widget child;
  const _KbPad({required this.child});
  @override
  Widget build(BuildContext context) {
    // the body ends above the bottom bar; the keyboard covers the bar first
    final kb = MediaQuery.viewInsetsOf(context).bottom;
    final bar = isWide(context) ? 0.0 : 64 + MediaQuery.paddingOf(context).bottom;
    final pad = kb > bar ? kb - bar : 0.0;
    return Padding(
      padding: EdgeInsets.only(bottom: pad),
      child: MediaQuery.removeViewInsets(context: context, removeBottom: pad > 0, child: child),
    );
  }
}
