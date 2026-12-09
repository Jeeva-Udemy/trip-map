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

/// The server's signed permission for one video (valid ~30 minutes to start it; kept with the finished video).
class VideoTicket {
  final String token;
  final int exp; // ms since epoch
  const VideoTicket(this.token, this.exp);
  bool get valid => token.isNotEmpty && DateTime.now().millisecondsSinceEpoch < exp;
}

/// Real payments (Razorpay Standard Checkout). Subscribe opens the backend's checkout page when the server has
/// RAZORPAY_KEY_ID / RAZORPAY_KEY_SECRET (status.payOn); without them it still shows the "coming soon" page.
const kPaymentsLive = true;

class VideoAccess {
  static VideoStatus? last;

  static Future<void> _tok() async {
    if (!Auth.tokValid()) await Auth.withTok();
  }

  static Future<VideoStatus> status() async {
    await _tok();
    return last = VideoStatus.fromJson(await Backend.api('videoStatus'));
  }

  /// About to make a video: the server counts it FIRST (using up the free one when that is the reason) and gives a
  /// signed ticket for this one video. Save / Share only work with a ticket. Throws the server's message when the
  /// user may not make a video.
  static Future<VideoTicket> start() async {
    await _tok();
    final j = await Backend.api('videoStart');
    last = VideoStatus.fromJson(j);
    final t = VideoTicket(toS(j['ticket']), toI(j['ticketExp']));
    if (!t.valid) throw 'Could not start the video. Please try again.';
    return t;
  }

  /// The Razorpay checkout page (served by the backend at /pay/<token>) for one subscription period.
  static Future<String> payUrl() async {
    await _tok();
    final j = await Backend.api('videoPay');
    final page = toS(j['page']);
    final u = page.isNotEmpty ? '${Backend.burl().replaceAll(RegExp(r'/+$'), '')}/pay/$page' : toS(j['url']);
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
