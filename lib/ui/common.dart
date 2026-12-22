import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/store.dart';
import '../core/util.dart';
import '../services/places.dart';
import '../state/app_state.dart';

/// The one app state shared by all screens.
final app = AppState();

/// Lets the app show pop-ups from anywhere (e.g. access requests).
final navKey = GlobalKey<NavigatorState>();

/// The pop-up used before every access request in the app.
Future<bool> permPopup(String icon, String title, String msg, String ok, String? cancel) async {
  final c = navKey.currentContext;
  if (c == null) return true;
  return await showDialog<bool>(
        context: c,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: TG.card,
          title: Row(children: [
            Icon(emojiIcon(icon), color: TG.mk, size: 26),
            gap(10),
            Expanded(child: Text(title)),
          ]),
          content: Text(msg),
          actions: [
            if (cancel != null) TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(cancel)),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
          ],
        ),
      ) ??
      false;
}

// ---------------- colours (same as the web app's day / night themes) ----------------
class TG {
  /// Appearance chosen in Settings: 'light' (default), 'dark' or 'system' (follow the phone).
  static String get mode {
    final v = Store.ls('theme')?.toString();
    return v == 'dark' || v == 'system' ? v! : 'light';
  }

  static bool get light => mode == 'system'
      ? WidgetsBinding.instance.platformDispatcher.platformBrightness != Brightness.dark
      : mode == 'light';
  static Color get bg => light ? const Color(0xFFF4F0E6) : const Color(0xFF08100C);
  static Color get card => light ? const Color(0xFFFFFDF8) : const Color(0xFF101A14);
  static Color get tx => light ? const Color(0xFF18221C) : const Color(0xFFF4F1EA);
  static Color get mu => light ? const Color(0xFF5D6A61) : const Color(0xFFA7B3AA);
  static Color get bd => light ? const Color(0xFFDDD5C4) : const Color(0xFF22302A);
  static Color get mk => light ? const Color(0xFF1F8A55) : const Color(0xFF2FA36B);
  static Color get ok => light ? const Color(0xFF1F8A55) : const Color(0xFF4CC58A);
  static Color get coral => light ? const Color(0xFFE2493E) : const Color(0xFFFF5A4E);
  static Color get soft => light ? const Color(0x0A000000) : const Color(0x0AFFFFFF);
  static const rt = Color(0xFF1A73E8);
  static const warn = Color(0xFFE8710A);
  static const bad = Color(0xFFD93025);
}

/// The app's text sizes. Use these instead of other numbers so every screen reads the same.
class TS {
  static const double xs = 11; // tiny labels (never smaller)
  static const double s = 12; // captions, chips, secondary lines
  static const double m = 13; // muted body text
  static const double body = 14; // normal text
  static const double l = 16; // card titles, emphasised values
  static const double xl = 18; // sheet / dialog titles
  static const double xxl = 22; // page titles
}

/// Wide screens (tablet, desktop browser): side panel and navigation rail instead of the bottom sheet / bar.
bool isWide(BuildContext c) => MediaQuery.sizeOf(c).width >= 720;

/// Icons for the emoji the app logic passes to pop-ups (the logic stays platform-neutral).
IconData emojiIcon(String e) => const {
      '📍': Icons.location_on_outlined,
      '🔒': Icons.lock_outline,
      '🖼️': Icons.photo_library_outlined,
      '📷': Icons.photo_camera_outlined,
      '🔔': Icons.notifications_none,
      '🚕': Icons.local_taxi_outlined,
      '🚆': Icons.train_outlined,
      '🚏': Icons.signpost_outlined,
      '🚌': Icons.directions_bus_outlined,
      '🚶': Icons.directions_walk,
      '🚗': Icons.directions_car_outlined,
    }[e] ??
    Icons.info_outline;

/// Travel modes of the place details ('bike' = bicycle, 'moto' = motorbike).
IconData modeIcon(String m) => const {
      'foot': Icons.directions_walk,
      'bike': Icons.directions_bike,
      'moto': Icons.two_wheeler,
      'car': Icons.directions_car,
      'train': Icons.train,
      'bus': Icons.directions_bus,
    }[m] ??
    Icons.directions;

Color hexColor(String h) {
  final s = h.replaceAll('#', '');
  return Color(int.parse(s.length == 6 ? 'FF$s' : s, radix: 16));
}

ThemeData buildTheme() {
  final light = TG.light;
  final scheme = ColorScheme(
    brightness: light ? Brightness.light : Brightness.dark,
    primary: TG.mk,
    onPrimary: Colors.white,
    secondary: TG.coral,
    onSecondary: Colors.white,
    error: TG.bad,
    onError: Colors.white,
    surface: TG.card,
    onSurface: TG.tx,
    secondaryContainer: TG.mk.withValues(alpha: .18),
    onSecondaryContainer: TG.tx,
  );
  final base = Typography.material2021(platform: TargetPlatform.android).englishLike;
  final text = base
      .copyWith(
        headlineSmall: base.headlineSmall?.copyWith(fontSize: TS.xxl, fontWeight: FontWeight.w700),
        titleLarge: base.titleLarge?.copyWith(fontSize: TS.xl, fontWeight: FontWeight.w700),
        titleMedium: base.titleMedium?.copyWith(fontSize: TS.l, fontWeight: FontWeight.w600),
        titleSmall: base.titleSmall?.copyWith(fontSize: TS.body, fontWeight: FontWeight.w600),
        bodyLarge: base.bodyLarge?.copyWith(fontSize: TS.l),
        bodyMedium: base.bodyMedium?.copyWith(fontSize: TS.body),
        bodySmall: base.bodySmall?.copyWith(fontSize: TS.s),
        labelLarge: base.labelLarge?.copyWith(fontSize: TS.body, fontWeight: FontWeight.w600),
        labelMedium: base.labelMedium?.copyWith(fontSize: TS.s),
        labelSmall: base.labelSmall?.copyWith(fontSize: TS.xs),
      )
      .apply(bodyColor: TG.tx, displayColor: TG.tx);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: TG.bg,
    cardColor: TG.card,
    dividerColor: TG.bd,
    textTheme: text,
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: TG.soft,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: TG.bd)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: TG.bd)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    ),
    // primary actions are the brand green; blue (TG.rt) is kept for routes and navigation, red for delete / exit
    filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
            backgroundColor: TG.mk,
            foregroundColor: Colors.white,
            minimumSize: const Size(48, 44),
            shape: const StadiumBorder())),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
            foregroundColor: TG.tx, side: BorderSide(color: TG.bd), minimumSize: const Size(48, 44), shape: const StadiumBorder())),
    chipTheme: ChipThemeData(side: BorderSide(color: TG.bd)),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: TG.mk.withValues(alpha: .18),
        selectedForegroundColor: TG.tx,
        foregroundColor: TG.mu,
        side: BorderSide(color: TG.bd),
        textStyle: const TextStyle(fontSize: TS.s, fontWeight: FontWeight.w600),
        visualDensity: VisualDensity.compact,
      ),
    ),
    // every bottom sheet: same colour, a drag handle and rounded top corners
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: TG.card,
      modalBackgroundColor: TG.card,
      showDragHandle: true,
      dragHandleColor: TG.bd,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: TG.card,
      indicatorColor: TG.mk.withValues(alpha: .18),
      labelTextStyle: WidgetStatePropertyAll(TextStyle(fontSize: TS.s, fontWeight: FontWeight.w600, color: TG.tx)),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: TG.card,
      indicatorColor: TG.mk.withValues(alpha: .18),
    ),
  );
}

// ---------------- small helpers ----------------
/// OpenStreetMap's editor at a point (zoomed in to one building), to add a missing place there.
/// Edits made there reach the map's labels within about a week, and routing within a few days.
String osmEditUrl(double lat, double lng) =>
    'https://www.openstreetmap.org/edit?editor=id#map=19/${lat.toStringAsFixed(6)}/${lng.toStringAsFixed(6)}';

Future<void> openUrl(String u) async {
  try {
    await launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication);
  } catch (_) {}
}

Widget mu(String t, {double size = TS.m, int? maxLines}) => Text(t,
    maxLines: maxLines, overflow: maxLines != null ? TextOverflow.ellipsis : null, style: TextStyle(color: TG.mu, fontSize: tsNorm(size)));

/// Snaps any text size to the app's scale ([TS]).
double tsNorm(double v) => v <= 11 ? TS.xs : v < 12.5 ? TS.s : v < 13.5 ? TS.m : v < 15 ? TS.body : v < 17 ? TS.l : v < 20 ? TS.xl : v;

Widget gap([double h = 8]) => SizedBox(height: h, width: h);

/// The title row every bottom sheet starts with: icon, title, optional actions and a close button.
Widget sheetHead(BuildContext context, String title, {IconData? icon, List<Widget> actions = const []}) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 6, 6),
      child: Row(children: [
        if (icon != null) ...[Icon(icon, color: TG.mk), gap(10)],
        Expanded(child: Text(title, style: const TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
        ...actions,
        IconButton(tooltip: 'Close', onPressed: () => Navigator.maybePop(context), icon: const Icon(Icons.close)),
      ]),
    );

/// Messages from the app logic may start with an emoji (they are also used on the web app); the Flutter app
/// shows them without it, so toasts and the panel's message read the same on every phone.
String plainMsg(String m) => m.replaceFirst(_leadEmoji, '');
final _leadEmoji = RegExp(r'^(?:[\u{1F000}-\u{1FAFF}\u{2190}-\u{21FF}\u{2300}-\u{27BF}\u{2B00}-\u{2BFF}\u{FE0F}\u{200D}]+\s*)+', unicode: true);

/// A page or section title.
Widget pageTitle(String t, {double size = TS.xxl}) =>
    Text(t, style: TextStyle(fontSize: size, fontWeight: FontWeight.w700));

/// Nothing to show yet: an icon, one short line and (optionally) the next step as a button.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String text;
  final String? action;
  final VoidCallback? onAction;
  const EmptyState({super.key, required this.icon, required this.text, this.action, this.onAction});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 40, color: TG.mu.withValues(alpha: .7)),
            gap(10),
            Text(text, textAlign: TextAlign.center, style: TextStyle(color: TG.mu, fontSize: TS.m, height: 1.35)),
            if (action != null && onAction != null) ...[
              gap(12),
              FilledButton.tonal(onPressed: onAction, child: Text(action!)),
            ],
          ]),
        ),
      );
}

/// A small icon + text pair (fee, season, rating… in place rows).
Widget iconText(IconData ic, String t, {Color? color, double size = TS.s}) => Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(ic, size: size + 2, color: color ?? TG.mu),
      const SizedBox(width: 3),
      Flexible(child: Text(t, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: size, color: color ?? TG.mu))),
    ]);

class TgCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets? margin;
  const TgCard({super.key, required this.child, this.margin});
  @override
  Widget build(BuildContext context) => Container(
        margin: margin ?? const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: TG.card, borderRadius: BorderRadius.circular(16), border: Border.all(color: TG.bd)),
        child: child,
      );
}

class Badge2 extends StatelessWidget {
  final String text;
  final bool green;
  const Badge2(this.text, {super.key, this.green = false});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
            color: green ? TG.ok.withValues(alpha: .18) : TG.soft,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: green ? TG.ok : TG.bd)),
        child: Text(text, style: TextStyle(fontSize: TS.s, color: green ? TG.ok : TG.mu, fontWeight: FontWeight.w600)),
      );
}

/// Skeleton rows while loading (they pulse, so they read as "loading", not as something broken).
class Skel extends StatefulWidget {
  final int n;
  const Skel([this.n = 4, Key? key]) : super(key: key);
  @override
  State<Skel> createState() => _SkelState();
}

class _SkelState extends State<Skel> with SingleTickerProviderStateMixin {
  late final AnimationController pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 900), lowerBound: .45, upperBound: 1)
        ..repeat(reverse: true);

  @override
  void dispose() {
    pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = TG.light ? const Color(0x14000000) : const Color(0x18FFFFFF);
    return FadeTransition(
      opacity: pulse,
      child: Column(
        children: [
          for (var i = 0; i < widget.n; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(children: [
                CircleAvatar(radius: 15, backgroundColor: c),
                gap(10),
                Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  FractionallySizedBox(
                      widthFactor: (45 + ((i * 17) % 35)) / 100,
                      child: Container(height: 14, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(6)))),
                  gap(8),
                  FractionallySizedBox(
                      widthFactor: .3,
                      child: Container(height: 11, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(6)))),
                ])),
              ]),
            )
        ],
      ),
    );
  }
}

const _srcMark = {'ok': '✓', 'no': '–'};

/// "✓ Our database  ⟳ OpenStreetMap  – TomTom"
class SrcChips extends StatelessWidget {
  final Map<String, String> s;
  const SrcChips(this.s, {super.key});
  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, runSpacing: 6, children: [
        for (final k in s.keys)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: s[k] == 'ok' ? TG.ok : TG.bd)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (s[k] == 'wait')
                const SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.6))
              else
                Text(_srcMark[s[k]] ?? '', style: TextStyle(fontSize: TS.xs, color: s[k] == 'ok' ? TG.ok : TG.mu)),
              const SizedBox(width: 4),
              Text(srcNames[k] ?? k, style: TextStyle(fontSize: TS.xs, color: s[k] == 'ok' ? TG.ok : TG.mu)),
            ]),
          )
      ]);
}

Widget spin([double s = 14]) => SizedBox(width: s, height: s, child: const CircularProgressIndicator(strokeWidth: 2));

/// Network image with an offline cache (photos saved for offline open without internet).
Widget netImg(String url, {double? w, double? h, BoxFit fit = BoxFit.cover}) => CachedNetworkImage(
      imageUrl: url,
      width: w,
      height: h,
      fit: fit,
      placeholder: (_, __) => Container(width: w, height: h, color: TG.soft),
      errorWidget: (_, __, ___) => const SizedBox.shrink(),
    );

// ---------------- dialogs (the web app's uiModal) ----------------
class ModalErr {
  final String text;
  ModalErr(this.text);
}

/// A bottom panel that keeps clear of the phone's own back / home buttons or gesture bar (whatever the phone
/// uses — nothing is added when it has none) and of the keyboard. Use it instead of showModalBottomSheet:
/// Flutter's own one only keeps clear of the top and the sides.
Future<T?> showAppSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  bool isScrollControlled = false,
  bool useSafeArea = true,
  bool? showDragHandle,
}) =>
    showModalBottomSheet<T>(
      context: context,
      backgroundColor: backgroundColor,
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      showDragHandle: showDragHandle,
      builder: (ctx) => _SheetSafe(child: builder(ctx)),
    );

class _SheetSafe extends StatelessWidget {
  final Widget child;
  const _SheetSafe({required this.child});
  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    // the system bar at the bottom (buttons or gesture line), and the keyboard when it is open
    final bottom = mq.viewInsets.bottom > 0 ? mq.viewInsets.bottom : mq.viewPadding.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      // what is inside already sits above the bar: don't let it add the same space again
      child: MediaQuery.removePadding(context: context, removeBottom: true, child: MediaQuery.removeViewInsets(
          context: context, removeBottom: true, child: child)),
    );
  }
}

/// A dialog with an optional body; the action shows a spinner while it runs and can return an error text.
Future<bool> uiModal(
  BuildContext context, {
  required String title,
  String msg = '',
  Widget? body,
  String ok = 'OK',
  String cancel = 'Cancel',
  bool noCancel = false,
  bool danger = false,
  String busy = 'Working…',
  FutureOr<String?> Function()? action,
}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => _Modal(
        title: title,
        msg: msg,
        body: body,
        ok: ok,
        cancel: cancel,
        noCancel: noCancel,
        danger: danger,
        busy: busy,
        action: action),
  );
  return r == true;
}

class _Modal extends StatefulWidget {
  final String title, msg, ok, cancel, busy;
  final Widget? body;
  final bool noCancel, danger;
  final FutureOr<String?> Function()? action;
  const _Modal(
      {required this.title,
      required this.msg,
      required this.ok,
      required this.cancel,
      required this.busy,
      this.body,
      required this.noCancel,
      required this.danger,
      this.action});
  @override
  State<_Modal> createState() => _ModalState();
}

class _ModalState extends State<_Modal> {
  bool working = false;
  String err = '';

  Future<void> _ok() async {
    if (widget.action == null) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      err = '';
      working = true;
    });
    try {
      final e = await widget.action!();
      if (!mounted) return;
      if (e != null) {
        setState(() {
          err = e;
          working = false;
        });
        return;
      }
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        err = errMsg(e, 'Something went wrong. Please try again.');
        working = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        backgroundColor: TG.card,
        title: Text(widget.title, style: const TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700)),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (widget.msg.isNotEmpty) Text(widget.msg, style: TextStyle(color: TG.mu)),
            if (widget.body != null) ...[gap(10), widget.body!],
            if (err.isNotEmpty) ...[gap(8), Text(err, style: const TextStyle(color: TG.bad))],
            if (working) ...[
              gap(12),
              Row(children: [spin(18), gap(10), Text(widget.busy)])
            ],
          ]),
        )),
        actions: working
            ? []
            : [
                if (!widget.noCancel) TextButton(onPressed: () => Navigator.pop(context, false), child: Text(widget.cancel)),
                FilledButton(
                    style: widget.danger ? FilledButton.styleFrom(backgroundColor: TG.bad, foregroundColor: Colors.white) : null,
                    onPressed: _ok,
                    child: Text(widget.ok)),
              ],
      );
}

Future<bool> uiConfirm(BuildContext c, String title, String msg, String ok, {bool danger = false}) =>
    uiModal(c, title: title, msg: msg, ok: ok, danger: danger);

// ---------------- seasons / times of day ----------------
class Opt {
  final String k, n, ic, m;
  const Opt(this.k, this.n, this.ic, [this.m = '']);

  /// The season / time of day as an icon.
  IconData get icon => const {
        'summer': Icons.wb_sunny_outlined,
        'monsoon': Icons.umbrella,
        'autumn': Icons.eco_outlined,
        'winter': Icons.ac_unit,
        'morning': Icons.wb_twilight,
        'day': Icons.light_mode_outlined,
        'evening': Icons.wb_twilight,
        'night': Icons.nightlight_outlined,
      }[k] ??
      Icons.event_available;
}

const seas = [
  Opt('summer', 'Summer', '☀️', 'Mar–May'),
  Opt('monsoon', 'Monsoon', '🌧️', 'Jun–Sep'),
  Opt('autumn', 'Post-monsoon', '🍂', 'Oct–Nov'),
  Opt('winter', 'Winter', '❄️', 'Dec–Feb'),
];
const tods = [
  Opt('morning', 'Morning', '🌅'),
  Opt('day', 'Daytime', '🌞'),
  Opt('evening', 'Evening', '🌇'),
  Opt('night', 'Night', '🌙'),
];

String seasonOf([DateTime? d]) {
  final m = (d ?? DateTime.now()).month;
  return m >= 3 && m <= 5
      ? 'summer'
      : m >= 6 && m <= 9
          ? 'monsoon'
          : m >= 10 && m <= 11
              ? 'autumn'
              : 'winter';
}

Opt? sv(String k) {
  for (final x in seas) {
    if (x.k == k) return x;
  }
  return null;
}

List<String> keysOf(String v) => v.split(',').where((s) => s.isNotEmpty).toList();
String seasTxt(String v) => keysOf(v).map((k) => sv(k)?.n ?? '').where((s) => s.isNotEmpty).join(', ');
String todTxt(String v) =>
    keysOf(v).map((k) => tods.where((x) => x.k == k).map((x) => x.n).firstOrNull ?? '').where((s) => s.isNotEmpty).join(', ');

String tripSeason() {
  final f = parseYmd(app.dest?.dFrom);
  return seasonOf(f);
}

/// Multi-select chips (seasons, times of day).
class ChipsPick extends StatefulWidget {
  final List<Opt> opts;
  final Set<String> sel;
  const ChipsPick(this.opts, this.sel, {super.key});
  @override
  State<ChipsPick> createState() => _ChipsPickState();
}

class _ChipsPickState extends State<ChipsPick> {
  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, runSpacing: 6, children: [
        for (final x in widget.opts)
          FilterChip(
            avatar: Icon(x.icon, size: 18),
            showCheckmark: false,
            label: Text('${x.n}${x.m.isNotEmpty ? '  ${x.m}' : ''}', style: const TextStyle(fontSize: TS.m)),
            selected: widget.sel.contains(x.k),
            onSelected: (v) => setState(() => v ? widget.sel.add(x.k) : widget.sel.remove(x.k)),
          )
      ]);
}

/// Best season + time of day + tip.
class TimeForm {
  final Set<String> s = {}, t = {};
  final tip = TextEditingController();
  TimeForm([String season = '', String tod = '', String tp = '']) {
    s.addAll(keysOf(season));
    t.addAll(keysOf(tod));
    tip.text = tp;
  }
  String get season => seas.where((x) => s.contains(x.k)).map((x) => x.k).join(',');
  String get tod => tods.where((x) => t.contains(x.k)).map((x) => x.k).join(',');
  void reset() {
    s.clear();
    t.clear();
    tip.clear();
  }

  Widget widget() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        mu('Best season (choose any)'),
        gap(4),
        ChipsPick(seas, s),
        gap(10),
        mu('Best time of day'),
        gap(4),
        ChipsPick(tods, t),
        gap(10),
        TextField(
            controller: tip,
            maxLength: 200,
            decoration: const InputDecoration(hintText: 'Tip (optional), e.g. Go before 9 am to beat the crowds')),
      ]);
}

/// Entry fee: Not sure / Free / Paid ₹amount + details.
class FeeBox extends StatefulWidget {
  final FeeVal v;
  const FeeBox(this.v, {super.key});
  @override
  State<FeeBox> createState() => _FeeBoxState();
}

class FeeVal {
  String kind = '';
  final amt = TextEditingController(), note = TextEditingController();

  /// null = amount missing; '' = not sure
  String? get val {
    if (kind == 'free') return 'Free';
    if (kind == 'paid') {
      final a = amt.text.trim();
      if (a.isEmpty) return null;
      return '₹$a${note.text.trim().isNotEmpty ? ' · ${note.text.trim()}' : ''}';
    }
    return '';
  }

  void reset() {
    kind = '';
    amt.clear();
    note.clear();
  }
}

class _FeeBoxState extends State<FeeBox> {
  @override
  Widget build(BuildContext context) {
    final v = widget.v;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        DropdownButton<String>(
          value: v.kind,
          items: const [
            DropdownMenuItem(value: '', child: Text('Not sure')),
            DropdownMenuItem(value: 'free', child: Text('Free')),
            DropdownMenuItem(value: 'paid', child: Text('Paid')),
          ],
          onChanged: (x) => setState(() => v.kind = x ?? ''),
        ),
        if (v.kind == 'paid') ...[
          gap(10),
          Expanded(
              child: TextField(
                  controller: v.amt,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(hintText: 'Amount in ₹'))),
        ],
      ]),
      if (v.kind == 'paid')
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: TextField(
              controller: v.note,
              maxLength: 80,
              decoration: const InputDecoration(hintText: 'Details (optional), e.g. kids ₹10, camera ₹50')),
        ),
    ]);
  }
}

// ---------------- toast with undo ----------------
class ToastHost extends StatefulWidget {
  final Widget child;
  const ToastHost({super.key, required this.child});
  @override
  State<ToastHost> createState() => ToastHostState();
}

class ToastHostState extends State<ToastHost> with SingleTickerProviderStateMixin {
  String? text;
  String? btn;
  VoidCallback? fn;
  Timer? t;
  late final AnimationController prog = AnimationController(vsync: this);

  void show(String m, {String? btn, VoidCallback? fn, int ms = 4000}) {
    m = plainMsg(m);
    t?.cancel();
    setState(() {
      text = m;
      this.btn = btn;
      this.fn = fn;
    });
    prog
      ..duration = Duration(milliseconds: ms)
      ..forward(from: 0);
    t = Timer(Duration(milliseconds: ms), () {
      if (mounted) setState(() => text = null);
    });
  }

  @override
  void dispose() {
    prog.dispose();
    t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        widget.child,
        if (text != null)
          Positioned(
            left: 12,
            right: 12,
            bottom: 86 + MediaQuery.of(context).padding.bottom,
            child: Material(
              elevation: 8,
              color: TG.tx,
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                  child: Row(children: [
                    Expanded(
                        child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(text!, style: TextStyle(color: TG.bg, fontSize: TS.body)),
                    )),
                    if (btn != null)
                      TextButton(
                          onPressed: () {
                            t?.cancel();
                            final f = fn;
                            setState(() => text = null);
                            f?.call();
                          },
                          child: Text(btn!, style: TextStyle(color: TG.coral, fontWeight: FontWeight.w700))),
                  ]),
                ),
                AnimatedBuilder(
                    animation: prog,
                    builder: (_, __) => LinearProgressIndicator(
                        value: 1 - prog.value, minHeight: 2, backgroundColor: Colors.transparent, color: TG.coral)),
              ]),
            ),
          ),
      ]);
}

// ---------------- full-screen loader with source status ----------------
class LoaderOverlay extends StatelessWidget {
  const LoaderOverlay({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: app,
      builder: (_, __) {
        if (!app.ldOn) return const SizedBox.shrink();
        return Positioned.fill(
          child: Container(
            color: Colors.black45,
            alignment: Alignment.center,
            child: Container(
              margin: const EdgeInsets.all(30),
              padding: const EdgeInsets.all(22),
              constraints: const BoxConstraints(maxWidth: 380),
              decoration: BoxDecoration(color: TG.card, borderRadius: BorderRadius.circular(20)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox(width: 44, height: 44, child: CircularProgressIndicator(strokeWidth: 3)),
                gap(14),
                Text(app.ldTitle,
                    textAlign: TextAlign.center, style: const TextStyle(fontSize: TS.l, fontWeight: FontWeight.w700)),
                if (app.ldSub.isNotEmpty) ...[gap(6), mu(app.ldSub)],
                if (app.ldSrc != null) ...[gap(10), SrcChips(app.ldSrc!)],
                if (app.ldCount.isNotEmpty) ...[gap(8), mu(app.ldCount, size: 12)],
              ]),
            ),
          ),
        );
      });
}

// ---------------- light / dark mode ----------------
final themeRev = ValueNotifier<int>(0);
void setTheme(String t) {
  Store.lsSet('theme', t);
  themeRev.value++;
  app.notify();
}
