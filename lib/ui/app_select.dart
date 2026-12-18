import 'package:flutter/widgets.dart';

import '../state/app_state.dart';
import 'common.dart';

/// Rebuilds only when the part of the app state it uses changes — not on every change of the whole state.
///
/// [select] picks that part (use a record for several values: `(a.curTab, a.navOn)`; records compare by value).
/// The app notifies on every key press and GPS fix; screens that only care about a few fields stay still.
class AppSelect<T> extends StatefulWidget {
  final T Function(AppState a) select;
  final Widget Function(BuildContext context, T value) builder;
  const AppSelect({super.key, required this.select, required this.builder});
  @override
  State<AppSelect<T>> createState() => _AppSelectState<T>();
}

class _AppSelectState<T> extends State<AppSelect<T>> {
  late T _v = widget.select(app);

  @override
  void initState() {
    super.initState();
    app.addListener(_on);
  }

  @override
  void didUpdateWidget(AppSelect<T> old) {
    super.didUpdateWidget(old);
    _v = widget.select(app);
  }

  @override
  void dispose() {
    app.removeListener(_on);
    super.dispose();
  }

  void _on() {
    final v = widget.select(app);
    if (v != _v && mounted) setState(() => _v = v);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _v);
}

/// The app's changes, passed on only while [tab] is the open tab (plus once when it opens), for pages that are
/// kept alive but hidden: they no longer redraw on every key press and GPS fix of another tab.
Listenable whenTab(String tab) => _relays.putIfAbsent(tab, () => _TabRelay(tab));
final _relays = <String, _TabRelay>{};

class _TabRelay extends ChangeNotifier {
  final String tab;
  bool _was;
  _TabRelay(this.tab) : _was = app.curTab == tab {
    app.addListener(_on);
  }

  void _on() {
    final now = app.curTab == tab;
    if (now || _was) notifyListeners(); // open, or just closed (one last redraw is harmless)
    _was = now;
  }
}
