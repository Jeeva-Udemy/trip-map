import 'package:flutter/foundation.dart';

import '../core/util.dart';

/// A marker drawn on the map by one of the extra features (hazards, fuel stops, hotels, meet-up point, photos).
class XPt {
  final LL p;
  final String letter, color, label;
  final String kind; // what a tap opens (e.g. 'hz:<id>', 'photo:<id>')
  const XPt(this.p, this.letter, this.color, {this.label = '', this.kind = ''});
}

/// Extra markers on the map, in named groups that each feature sets and clears on its own.
class MapExtras extends ChangeNotifier {
  static final i = MapExtras._();
  MapExtras._();

  final Map<String, List<XPt>> _g = {};

  /// A marker with a [XPt.kind] was tapped (set by the map screen, e.g. to open a hazard or a photo).
  static void Function(String kind)? onTap;

  void set(String group, List<XPt> pts) {
    if (pts.isEmpty) {
      if (_g.remove(group) != null) notifyListeners();
      return;
    }
    _g[group] = pts;
    notifyListeners();
  }

  void clear(String group) => set(group, const []);
  bool has(String group) => _g[group]?.isNotEmpty == true;

  Iterable<XPt> get all sync* {
    for (final l in _g.values) {
      yield* l;
    }
  }
}
