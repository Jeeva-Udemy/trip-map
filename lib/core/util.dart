export 'errors.dart';

import 'dart:math' as math;

/// A point: a = latitude, o = longitude (same short names as the web app).
class LL {
  final double a, o;
  const LL(this.a, this.o);
  List<double> toJson() => [a, o];
  static LL fromJson(dynamic v) {
    if (v is List) return LL(toD(v[0]), toD(v[1]));
    if (v is Map) {
      return LL(toD(v['a'] ?? v['lat']), toD(v['o'] ?? v['lng']));
    }
    return const LL(0, 0);
  }

  @override
  bool operator ==(Object other) => other is LL && other.a == a && other.o == o;
  @override
  int get hashCode => Object.hash(a, o);
}

double toD(dynamic v, [double def = 0]) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v) ?? def;
  return def;
}

int toI(dynamic v, [int def = 0]) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? def;
  return def;
}

String toS(dynamic v) => v == null ? '' : v.toString();

bool isFin(double v) => !v.isNaN && !v.isInfinite;

/// Great-circle distance in km.
double hav(double a, double b, double c, double d) {
  const p = math.pi / 180;
  final x = math.sin((c - a) * p / 2), y = math.sin((d - b) * p / 2);
  final h = x * x + math.cos(a * p) * math.cos(c * p) * y * y;
  return 12742 * math.asin(math.sqrt(h));
}

double havLL(LL p, LL q) => hav(p.a, p.o, q.a, q.o);

/// "45 min" / "2 h 5 min"
String fmt(num m) {
  if (m < 60) return '${math.max(1, m.round())} min';
  return '${(m / 60).floor()} h ${(m % 60).round()} min';
}

/// "350 m" / "2.4 km"
String dist(num m) {
  if (m < 1000) return '${math.max(10, (m / 10).round() * 10)} m';
  return '${(m / 1000).toStringAsFixed(1)} km';
}

double bearing(LL p, LL q) {
  const r = math.pi / 180;
  final y = math.sin((q.o - p.o) * r) * math.cos(q.a * r);
  final x = math.cos(p.a * r) * math.sin(q.a * r) -
      math.sin(p.a * r) * math.cos(q.a * r) * math.cos((q.o - p.o) * r);
  return (math.atan2(y, x) / r + 360) % 360;
}

String compass(double b) => const [
      'north', 'north-east', 'east', 'south-east',
      'south', 'south-west', 'west', 'north-west'
    ][(b / 45).round() % 8];

String two(int n) => n.toString().padLeft(2, '0');
String ymd(DateTime x) => '${x.year}-${two(x.month)}-${two(x.day)}';
String today() => ymd(DateTime.now());

const _mon = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

DateTime? parseYmd(String? d) {
  if (d == null || d.isEmpty) return null;
  final p = d.split('-');
  if (p.length != 3) return null;
  return DateTime(int.tryParse(p[0]) ?? 2000, int.tryParse(p[1]) ?? 1, int.tryParse(p[2]) ?? 1);
}

/// "5 Dec" or "5 Dec 2026"
String fd(String? d, [bool year = false]) {
  final x = parseYmd(d);
  if (x == null) return '';
  return '${x.day} ${_mon[x.month - 1]}${year ? ' ${x.year}' : ''}';
}

String hm(DateTime x) {
  final h = x.hour % 12 == 0 ? 12 : x.hour % 12;
  return '$h:${two(x.minute)} ${x.hour < 12 ? 'am' : 'pm'}';
}

/// "5 Dec 2026, 4:30 pm"
String ft(num? ms) {
  if (ms == null || ms == 0) return '';
  final x = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
  return '${x.day} ${_mon[x.month - 1]} ${x.year}, ${hm(x)}';
}

/// "5 Dec, 04:30 pm"
String ftShort(num? ms) {
  if (ms == null || ms == 0) return '';
  final x = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
  return '${x.day} ${_mon[x.month - 1]}, ${hm(x)}';
}

String dayMon(num ms) {
  final x = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
  return '${x.day} ${_mon[x.month - 1]}';
}

/// "Mon, 5 Dec"
String wdDayMon(DateTime x) => '${_wd[x.weekday - 1]}, ${x.day} ${_mon[x.month - 1]}';

int nowMs() => DateTime.now().millisecondsSinceEpoch;

String newId() {
  final r = math.Random();
  return nowMs().toRadixString(36) + r.nextInt(1 << 30).toRadixString(36).padLeft(5, '0').substring(0, 5);
}

String slug(String x) => x
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
    .replaceAll(RegExp(r'^-|-$'), '');

/// Metres per screen pixel at a latitude and zoom (Web Mercator, 512px tiles in MapLibre).
double metersPerPixel(double lat, double zoom) =>
    156543.03392 * math.cos(lat * math.pi / 180) / math.pow(2, zoom) / 2;

/// Remove accents and punctuation: "Kodaikānal!" -> "kodaikanal" (Tamil / Hindi letters are kept)
String acNorm(String t) {
  var s = t.toLowerCase();
  const from = 'àáâãäåāăąèéêëēĕėęěìíîïĩīĭįòóôõöōŏőùúûüũūŭůűųçćĉċčñńņňýÿŷśšşžźż';
  const to = 'aaaaaaaaaeeeeeeeeeiiiiiiiiooooooooouuuuuuuuuucccccnnnnyyysssszzz';
  final b = StringBuffer();
  for (final ch in s.runes) {
    final c = String.fromCharCode(ch);
    final i = from.indexOf(c);
    b.write(i >= 0 ? to[i] : c);
  }
  // Tamil and Devanagari letters are kept, so "மதுரை" / "मदुरै" can be searched too
  return b.toString().replaceAll(RegExp(r'[^a-z0-9\u0B80-\u0BFF\u0900-\u097F]+'), ' ').trim();
}

/// Optimal-string-alignment distance with early exit (typo tolerance). Keeps only the rows it needs (the
/// current one, the one before, and the one before that for swapped letters) instead of a whole m×n table —
/// it runs for every word of every place while typing.
int osa(String a, String b, int max) {
  final m = a.length, n = b.length;
  if ((m - n).abs() > max) return max + 1;
  var p2 = List<int>.filled(n + 1, 0), p1 = List<int>.generate(n + 1, (j) => j), cur = List<int>.filled(n + 1, 0);
  for (var i = 1; i <= m; i++) {
    cur[0] = i;
    var lo = max + 1;
    for (var j = 1; j <= n; j++) {
      final c = a[i - 1] == b[j - 1] ? 0 : 1;
      var v = math.min(math.min(p1[j] + 1, cur[j - 1] + 1), p1[j - 1] + c);
      if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
        v = math.min(v, p2[j - 2] + 1);
      }
      cur[j] = v;
      if (v < lo) lo = v;
    }
    if (lo > max) return max + 1;
    final t = p2;
    p2 = p1;
    p1 = cur;
    cur = t;
  }
  return p1[n];
}

/// A hash of nested maps / lists / values (same content → same number), e.g. to skip re-sending unchanged map data.
int deepHash(Object? v) {
  if (v is Map) return Object.hashAll([for (final e in v.entries) Object.hash(e.key, deepHash(e.value))]);
  if (v is Iterable) return Object.hashAll(v.map(deepHash));
  return v.hashCode;
}

Map<String, dynamic> asMap(dynamic v) =>
    v is Map ? v.map((k, val) => MapEntry(k.toString(), val)) : <String, dynamic>{};

List<dynamic> asList(dynamic v) => v is List ? v : const [];

/// Deep copy of JSON-like data.
dynamic deepCopy(dynamic v) {
  if (v is Map) return v.map((k, val) => MapEntry(k.toString(), deepCopy(val)));
  if (v is List) return v.map(deepCopy).toList();
  return v;
}
