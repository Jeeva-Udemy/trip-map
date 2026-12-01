import '../core/util.dart';
import 'auth.dart';
import 'backend.dart';

/// Who may make a trip video (checked by the server):
///  'comp' = free access given by an admin (admins too), 'paid' = active subscription,
///  'free' = the 1 free video is still unused, 'none' = must subscribe.
class VideoStatus {
  final String kind;
  final int paidUntil; // ms since epoch, 0 = never paid
  final int price, days, videos;
  final bool payOn;
  VideoStatus(this.kind, this.paidUntil, this.price, this.days, this.videos, this.payOn);

  bool get canMake => kind != 'none';

  static VideoStatus fromJson(Map<String, dynamic> j) => VideoStatus(
        toS(j['kind']).isEmpty ? 'none' : toS(j['kind']),
        toI(j['paidUntil']),
        toI(j['price']) > 0 ? toI(j['price']) : 99,
        toI(j['days']) > 0 ? toI(j['days']) : 30,
        toI(j['videos']),
        j['payOn'] == true,
      );

  /// One line for the video screen.
  String get label {
    switch (kind) {
      case 'comp':
        return '⭐ Free video access';
      case 'paid':
        final d = DateTime.fromMillisecondsSinceEpoch(paidUntil);
        return '✅ Subscribed until ${d.day} ${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.month - 1]} ${d.year}';
      case 'free':
        return '🎁 Your first video is free';
      default:
        return 'Your free video is used';
    }
  }
}

/// Real payments (Razorpay) are switched off for now: Subscribe opens a "coming soon" page.
/// Set to true once Razorpay verification is done and the keys are in GitHub.
const kPaymentsLive = false;

class VideoAccess {
  static VideoStatus? last;

  static Future<void> _tok() async {
    if (!Auth.tokValid()) await Auth.withTok();
  }

  static Future<VideoStatus> status() async {
    await _tok();
    return last = VideoStatus.fromJson(await Backend.api('videoStatus'));
  }

  /// A video was made: the server counts it (and uses up the free one).
  static Future<VideoStatus> used() async {
    await _tok();
    return last = VideoStatus.fromJson(await Backend.api('videoUse'));
  }

  /// A Razorpay payment page for one subscription period.
  static Future<String> payUrl() async {
    await _tok();
    final j = await Backend.api('videoPay');
    final u = toS(j['url']);
    if (u.isEmpty) throw 'Could not open the payment page. Please try again.';
    return u;
  }

  // ---- admin ----
  static Future<List<Map<String, dynamic>>> freeList() async {
    await _tok();
    return asList((await Backend.api('videoFreeList'))['users']).map(asMap).toList();
  }

  static Future<void> setFree(String email, bool on, {String note = ''}) async {
    await _tok();
    await Backend.api('videoFreeSet', {'email': email, 'on': on, 'note': note});
  }
}
