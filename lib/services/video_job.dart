import 'package:flutter/foundation.dart';

import '../core/errors.dart';

import 'trip_video.dart';
import 'video_access.dart';

/// The trip video being made — kept outside the video screen, so closing or dragging the screen away does not
/// stop it. While it runs a small "Making your trip video" pill shows on the app (tap it to open the screen
/// again); when it finishes with the screen closed, the app says so and the pill turns into "Video ready".
class VideoJob extends ChangeNotifier {
  static final i = VideoJob._();
  VideoJob._();

  /// 'map' (the normal trip video) or '3d'.
  String kind = '';

  /// The trip and the options of the video being made (or last made).
  VTrip? trip;
  VOpts? opts;

  bool busy = false;
  bool _cancel = false;
  String msg = '';
  double prog = 0;

  /// Finished video: file path (phones) or '' (web, downloaded). Null while none.
  String? out;
  String? err;

  /// "Street views for 7 of 9 places" (3D video).
  String found = '';

  /// The server's ticket for the next video (kept when a video failed or was cancelled, so trying again is not
  /// counted twice) and the ticket of the finished one: Save / Share stay disabled without it.
  VideoTicket? tk, outTk;

  /// How many video screens are open (the pill and the "ready" message show only when none is).
  int viewers = 0;

  /// Finished (or failed) while no video screen was open and not looked at yet.
  bool unseen = false;

  bool get cancelled => _cancel;

  /// Shown on the pill and the video screen.
  bool get active => busy || unseen;

  /// This screen ([k], [t]) shows the current job.
  bool mine(String k, VTrip t) => kind == k && identical(trip, t);

  /// A video screen opened / closed. Called from initState / dispose, where the widget tree may not be
  /// rebuilt: the pill hears about it right after.
  void attach() {
    viewers++;
    unseen = false;
    Future.microtask(notifyListeners);
  }

  void detach() {
    if (viewers > 0) viewers--;
    Future.microtask(notifyListeners);
  }

  void cancel() {
    if (!busy) return;
    _cancel = true;
    msg = 'Stopping…';
    notifyListeners();
  }

  /// Forget the finished video (the pill's ✕, or options changed on the screen).
  void clear() {
    if (busy) return;
    out = null;
    outTk = null;
    err = null;
    found = '';
    unseen = false;
    notifyListeners();
  }

  /// Make a video in the background. [make] gets the progress callback and the "cancelled?" check and returns
  /// the finished file (and the 3D "found" line). [onDone] runs when it finished while no screen was open.
  Future<void> run({
    required String kind,
    required VTrip trip,
    required VOpts opts,
    required VideoTicket ticket,
    required Future<({String? out, String found})> Function(void Function(String, double) onProgress, bool Function() cancelled)
        make,
    void Function(bool ok, String? err)? onDone,
  }) async {
    if (busy) return;
    this.kind = kind;
    this.trip = trip;
    this.opts = opts;
    tk = ticket;
    busy = true;
    _cancel = false;
    unseen = false;
    out = null;
    outTk = null;
    err = null;
    found = '';
    msg = 'Getting ready…';
    prog = 0;
    notifyListeners();
    var cancelled = false;
    try {
      var last = 0;
      final r = await make((m, p) {
        msg = _cancel ? 'Stopping…' : m;
        prog = p;
        // the progress is reported many times a second: redraw at most ~8 times a second
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - last > 120 || p >= 1) {
          last = now;
          notifyListeners();
        }
      }, () => _cancel);
      out = r.out;
      found = r.found;
      outTk = tk; // this video used the ticket; the next one needs a new ticket
      tk = null;
    } on VideoCancelled {
      cancelled = true;
    } catch (e) {
      err = errMsg(e, 'Could not make the video ($e).');
    }
    busy = false;
    _cancel = false;
    if (!cancelled && viewers == 0) {
      unseen = true;
      onDone?.call(err == null, err);
    }
    notifyListeners();
  }
}
