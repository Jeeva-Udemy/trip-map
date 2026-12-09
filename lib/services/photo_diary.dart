import 'package:exif/exif.dart';
import 'package:image_picker/image_picker.dart';

import '../core/models.dart';
import '../core/util.dart';
import 'diary_store.dart';

/// Photo diary: photos from the trip, pinned where they were taken (the GPS position the camera saved in
/// the photo), shown on the map and used as stops in the trip video.
class PhotoDiary {
  /// Lets you pick photos from the gallery and adds them to [t]. Photos without a GPS position get [here]
  /// when they were taken in the last hour (else they are kept without a place; pin them later).
  /// Returns (added, without a position).
  static Future<(int, int)> pick(Trip t, {LL? here}) async {
    final files = await ImagePicker().pickMultiImage(requestFullMetadata: true);
    var added = 0, noGps = 0;
    for (final f in files) {
      try {
        final bytes = await f.readAsBytes();
        final info = await _info(bytes);
        var ll = info.$1;
        final taken = info.$2 ?? await f.lastModified().then((d) => d.millisecondsSinceEpoch).catchError((_) => nowMs());
        if (ll == null && here != null && (nowMs() - taken).abs() < 3600000) ll = here;
        if (ll == null) noGps++;
        final id = newId();
        final path = await DiaryStore.save(id, bytes);
        t.photos.add({
          'id': id,
          'path': path,
          if (ll != null) 'lat': ll.a,
          if (ll != null) 'lng': ll.o,
          't': taken,
          'n': '',
        });
        added++;
      } catch (_) {}
    }
    t.photos.sort((a, b) => toI(a['t']).compareTo(toI(b['t'])));
    return (added, noGps);
  }

  /// (GPS position, time taken) from the photo's EXIF data.
  static Future<(LL?, int?)> _info(List<int> bytes) async {
    Map<String, IfdTag> x;
    try {
      x = await readExifFromBytes(bytes);
    } catch (_) {
      return (null, null);
    }
    double? dms(String k, String refK) {
      final t = x[k];
      if (t == null) return null;
      final v = t.values.toList();
      if (v.length < 3) return null;
      double r(dynamic q) => q is Ratio ? (q.denominator == 0 ? double.nan : q.toDouble()) : toD(q, double.nan);
      var d = r(v[0]) + r(v[1]) / 60 + r(v[2]) / 3600;
      if (!isFin(d)) return null;
      final ref = (x[refK]?.printable ?? '').toUpperCase();
      if (ref.startsWith('S') || ref.startsWith('W')) d = -d;
      return d;
    }

    final la = dms('GPS GPSLatitude', 'GPS GPSLatitudeRef'), lo = dms('GPS GPSLongitude', 'GPS GPSLongitudeRef');
    final ll = la != null && lo != null && (la != 0 || lo != 0) && la.abs() <= 90 && lo.abs() <= 180 ? LL(la, lo) : null;
    int? t;
    final ds = (x['EXIF DateTimeOriginal'] ?? x['Image DateTime'])?.printable ?? '';
    final m = RegExp(r'^(\d{4}):(\d{2}):(\d{2}) (\d{2}):(\d{2}):(\d{2})').firstMatch(ds);
    if (m != null) {
      t = DateTime(toI(m.group(1)), toI(m.group(2)), toI(m.group(3)), toI(m.group(4)), toI(m.group(5)), toI(m.group(6)))
          .millisecondsSinceEpoch;
    }
    return (ll, t);
  }

  static Future<void> remove(Trip t, Map<String, dynamic> ph) async {
    t.photos.removeWhere((x) => x['id'] == ph['id']);
    await DiaryStore.delete(toS(ph['path']));
  }

  /// Photos that have a place, with their position.
  static List<(Map<String, dynamic>, LL)> pinned(Trip t) => [
        for (final p in t.photos)
          if (p['lat'] != null && p['lng'] != null) (p, LL(toD(p['lat']), toD(p['lng'])))
      ];
}
