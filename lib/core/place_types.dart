import 'models.dart';

/// A kind of place for the filter chips (Temple, Viewpoint, Museum, Waterfall…).
class PType {
  final String id, label, emoji;
  final RegExp re;
  PType(this.id, this.label, this.emoji, String pattern) : re = RegExp(pattern);
}

/// Place kinds, checked in this order (the first match wins: "waterfall" before "lake", "national park"
/// before "park"). Matched on the place's category and name.
class PlaceTypes {
  static final all = <PType>[
    PType('temple', 'Temple', '🛕',
        r'temple|church|mosque|worship|shrine|religious|gurudwara|gurdwara|dargah|basilica|cathedral|monastery|math\b|mutt\b|kovil|mandir|ashram'),
    PType('waterfall', 'Waterfall', '💦', r'falls|waterfall|cascade'),
    PType('viewpoint', 'Viewpoint', '🏞️', r'view|point|peak|sunset|sunrise|lookout|summit|top\b|seat\b|rock\b'),
    PType('museum', 'Museum', '🏛️', r'museum|gallery|planetarium|science cent|exhibition'),
    PType('heritage', 'Fort & heritage', '🏰', r'fort|palace|castle|monument|heritage|historic|archaeolog|memorial|ruins|tomb|caves?\b|stepwell'),
    PType('wildlife', 'Wildlife', '🐘', r'zoo|wildlife|safari|sanctuary|national park|tiger|elephant|bird|deer|reserve|aquarium'),
    PType('lake', 'Lake & dam', '🛶', r'lake|dam|river|reservoir|boat|backwater|pond|ghat'),
    PType('beach', 'Beach', '🏖️', r'beach|island|sea\b|shore|bay\b'),
    PType('park', 'Park & garden', '🌳', r'park|garden|botanical|rose|orchid|nursery|meadow|grass'),
    PType('nature', 'Nature & trek', '🥾', r'trek|trail|walk|forest|hill|valley|estate|plantation|tea\b|coffee|camp|adventure'),
    PType('shopping', 'Shopping', '🛍️', r'market|shop|bazaar|mall|street|emporium'),
    PType('food', 'Food', '🍽️', r'restaurant|cafe|café|food|bakery|dhaba|eatery'),
    PType('fun', 'Fun & rides', '🎡', r'amusement|theme park|water park|ride|game|fun\b|play'),
  ];

  static final other = PType('other', 'Other', '📍', r'^$');

  static final Map<String, String> _memo = {};

  /// The kind of [p] (its id).
  static String of(Place p) => _memo.putIfAbsent(p.key, () {
        final c = p.t.toLowerCase().replaceAll('_', ' '), t = '$c ${p.n.toLowerCase()}';
        // the category says more than the name ("Lake View Point" is a viewpoint by category)
        for (final x in all) {
          if (x.re.hasMatch(c)) return x.id;
        }
        for (final x in all) {
          if (x.re.hasMatch(t)) return x.id;
        }
        return other.id;
      });

  static PType byId(String id) => all.firstWhere((x) => x.id == id, orElse: () => other);

  /// The kinds present in [ps], most common first, with how many places each has.
  static List<(PType, int)> present(Iterable<Place> ps) {
    final n = <String, int>{};
    for (final p in ps) {
      final k = of(p);
      n[k] = (n[k] ?? 0) + 1;
    }
    final l = n.entries.map((e) => (byId(e.key), e.value)).toList()
      ..sort((a, b) => a.$1.id == 'other' ? 1 : (b.$1.id == 'other' ? -1 : b.$2.compareTo(a.$2)));
    return l;
  }
}
