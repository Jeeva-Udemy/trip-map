import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

import '../core/models.dart';
import '../core/store.dart';

/// Spoken turn-by-turn directions ("In 300 m, take the flyover on the left") in English, Tamil or Hindi,
/// spoken warnings (speed limit, speed breakers…) and the audio guide at places.
///
/// Turns are said three times like Google Maps: about 1 km before, about 300 m before and at the turn.
/// The phrases are built from the turn itself (type, direction, flyover / service road), not translated
/// from the router's English text, so Tamil and Hindi sound natural.
class Voice extends ChangeNotifier {
  static final i = Voice._();
  Voice._();

  static const langs = {'en': 'English', 'ta': 'தமிழ் (Tamil)', 'hi': 'हिन्दी (Hindi)'};
  static const _codes = {'en': 'en-IN', 'ta': 'ta-IN', 'hi': 'hi-IN'};

  FlutterTts? _tts;
  String _set = '';
  bool _missingSaid = false;

  /// Spoken directions on/off (on by default).
  bool get on => Store.ls('voice') != 'off';
  set on(bool v) {
    Store.lsSet('voice', v ? null : 'off');
    if (!v) stop();
    notifyListeners();
  }

  /// 'en', 'ta' or 'hi'.
  String get lang {
    final v = Store.ls('vlang')?.toString() ?? 'en';
    return _codes.containsKey(v) ? v : 'en';
  }

  set lang(String v) {
    Store.lsSet('vlang', v == 'en' ? null : v);
    _set = '';
    _missingSaid = false;
    notifyListeners();
  }

  /// Read the description aloud when you reach a place (audio guide).
  bool get autoGuide => Store.ls('autoGuide') == 1;
  set autoGuide(bool v) {
    Store.lsSet('autoGuide', v ? 1 : null);
    notifyListeners();
  }

  /// Something is being read out by the audio guide (the 🔊 button shows ⏹).
  bool reading = false;

  /// Called when the phone has no voice for Tamil / Hindi (the app shows a tip once).
  void Function(String msg)? onTip;

  Future<FlutterTts?> _engine() async {
    if (_tts != null) return _tts;
    try {
      final t = FlutterTts();
      await t.awaitSpeakCompletion(false);
      t.setCompletionHandler(() {
        if (reading) {
          reading = false;
          notifyListeners();
        }
      });
      t.setCancelHandler(() {
        if (reading) {
          reading = false;
          notifyListeners();
        }
      });
      _tts = t;
    } catch (_) {
      _tts = null;
    }
    return _tts;
  }

  /// Use [l] if the phone has a voice for it, else English. Returns the language really used.
  Future<String> _use(FlutterTts t, String l) async {
    if (_set == l) return l;
    var use = l;
    if (l != 'en') {
      var ok = true;
      try {
        final r = await t.isLanguageAvailable(_codes[l]!);
        ok = r == true || r == 1;
      } catch (_) {}
      if (!ok) {
        use = 'en';
        if (!_missingSaid) {
          _missingSaid = true;
          onTip?.call('No ${langs[l]} voice on this phone — speaking English. Add it in Settings → Text-to-speech.');
        }
      }
    }
    try {
      await t.setLanguage(_codes[use]!);
      await t.setSpeechRate(kIsWeb ? 1.0 : .5);
    } catch (_) {}
    _set = use;
    return use;
  }

  Future<void> _speak(String text, {String? l}) => _speakF((_) => text, l: l);

  /// Speaks the text made for the language really used (English when the phone has no Tamil / Hindi voice).
  Future<void> _speakF(String Function(String l) text, {String? l}) async {
    final t = await _engine();
    if (t == null) return;
    try {
      final used = await _use(t, l ?? lang);
      final s = text(used);
      if (s.trim().isEmpty) return;
      await t.speak(s);
    } catch (_) {}
  }

  Future<void> stop() async {
    reading = false;
    try {
      await _tts?.stop();
    } catch (_) {}
    notifyListeners();
  }

  // ---------------------------------------------------------------- navigation
  final Set<String> _said = {};

  /// A new navigation started (or the route changed a lot): every turn may be announced again.
  void reset() => _said.clear();

  /// Called on every GPS fix with the next turn and the metres to it.
  /// [leg] identifies the road being followed, [j] the turn on it.
  void navTurn(Object leg, int j, RStep s, double inM) {
    if (!on) return;
    final band = inM <= 70 ? 3 : (inM <= 380 ? 2 : (inM <= 1150 ? 1 : 0));
    if (band == 0) return;
    final base = '${identityHashCode(leg)}:$j';
    if (_said.contains('$base:$band')) return;
    // already closer than the bigger announcements: don't say them late
    for (var b = 1; b <= band; b++) {
      _said.add('$base:$b');
    }
    if (_said.length > 3000) _said.clear();
    // at the turn itself the band-2 one may have just been said: skip "now" for a very short step
    _speakF((l) => turnPhrase(s, band == 3 ? 0 : inM, lang: l));
  }

  /// Says phrase [k] (see [w]) once per event [key] (e.g. "hz:<id>", "arr:<place>").
  void once(String key, String k, {String n = '', String p = ''}) {
    if (!on || _said.contains(key)) return;
    _said.add(key);
    _speakF((l) => w(k, n: n, p: p, lang: l));
  }

  /// Says phrase [k] now.
  void sayK(String k, {String n = '', String p = ''}) {
    if (on) _speakF((l) => w(k, n: n, p: p, lang: l));
  }

  /// A sample, when the language is changed: "In 300 metres, keep left and take the flyover".
  void preview() => _speakF((l) => turnPhrase(RStep('', 0, 'fork', 'slight left', h: 'flyover'), 300, lang: l));

  /// Forget an event so it can be said again (e.g. the speed warning after you slowed down).
  void forget(String key) => _said.remove(key);

  // ---------------------------------------------------------------- audio guide
  /// Reads a place description aloud (in English: the descriptions come from English Wikipedia).
  Future<void> read(String text) async {
    if (reading) {
      await stop();
      return;
    }
    reading = true;
    notifyListeners();
    var t = text.replaceAll(RegExp(r'\s*\([^)]*\)'), '').trim();
    if (t.length > 3500) t = t.substring(0, 3500);
    await _speak(t, l: 'en');
  }

  // ---------------------------------------------------------------- phrases
  static const _w = {
    'en': {
      'in': 'In {d}', 'now': 'Now', 'm': '{n} metres', 'km': '{n} kilometres', 'km1': '1 kilometre',
      'left': 'turn left', 'right': 'turn right', 'slight left': 'keep slightly left', 'slight right': 'keep slightly right',
      'sharp left': 'turn sharp left', 'sharp right': 'turn sharp right', 'uturn': 'make a U-turn', 'straight': 'continue straight',
      'keepl': 'keep left', 'keepr': 'keep right', 'round': 'at the roundabout, take exit {n}', 'round0': 'enter the roundabout',
      'arrive': 'you will arrive at your destination', 'arrived': 'You have arrived at {p}',
      'flyover': 'take the flyover', 'service': 'take the service road', 'main': 'stay on the main road',
      'onto': ' onto {r}', 'reroute': 'Finding a new route', 'faster': 'Found a faster route',
      'slow': 'Slow down. The speed limit is {n}', 'start': 'Starting navigation to {p}',
      'breaker': 'Speed breaker ahead', 'pothole': 'Pothole ahead', 'police': 'Police check ahead',
      'accident': 'Accident reported ahead', 'flood': 'Water on the road ahead', 'other': 'Hazard reported ahead',
    },
    'ta': {
      'in': '{d}-இல்', 'now': 'இப்போது', 'm': '{n} மீட்டர்', 'km': '{n} கிலோமீட்டர்', 'km1': '1 கிலோமீட்டர்',
      'left': 'இடது பக்கம் திரும்பவும்', 'right': 'வலது பக்கம் திரும்பவும்', 'slight left': 'சற்று இடது பக்கமாகச் செல்லவும்',
      'slight right': 'சற்று வலது பக்கமாகச் செல்லவும்', 'sharp left': 'கூர்மையாக இடது பக்கம் திரும்பவும்',
      'sharp right': 'கூர்மையாக வலது பக்கம் திரும்பவும்', 'uturn': 'யு-டர்ன் செய்யவும்', 'straight': 'நேராகச் செல்லவும்',
      'keepl': 'இடது புறமாகச் செல்லவும்', 'keepr': 'வலது புறமாகச் செல்லவும்',
      'round': 'ரவுண்டானாவில் {n}-வது வழியில் வெளியேறவும்', 'round0': 'ரவுண்டானாவில் நுழையவும்',
      'arrive': 'நீங்கள் சேருமிடத்தை அடைவீர்கள்', 'arrived': 'நீங்கள் {p} வந்தடைந்துவிட்டீர்கள்',
      'flyover': 'மேம்பாலத்தில் செல்லவும்', 'service': 'சர்வீஸ் சாலையில் செல்லவும்', 'main': 'பிரதான சாலையிலேயே தொடரவும்',
      'onto': '', 'reroute': 'புதிய வழியைத் தேடுகிறது', 'faster': 'விரைவான வழி கிடைத்தது',
      'slow': 'வேகத்தைக் குறைக்கவும். வேக வரம்பு {n}', 'start': '{p}-க்கு வழிகாட்டுதல் தொடங்குகிறது',
      'breaker': 'முன்னால் வேகத்தடை உள்ளது', 'pothole': 'முன்னால் குழி உள்ளது', 'police': 'முன்னால் போலீஸ் சோதனை உள்ளது',
      'accident': 'முன்னால் விபத்து நடந்துள்ளது', 'flood': 'முன்னால் சாலையில் தண்ணீர் உள்ளது', 'other': 'முன்னால் ஆபத்து உள்ளது',
    },
    'hi': {
      'in': '{d} में', 'now': 'अब', 'm': '{n} मीटर', 'km': '{n} किलोमीटर', 'km1': '1 किलोमीटर',
      'left': 'बाएं मुड़ें', 'right': 'दाएं मुड़ें', 'slight left': 'थोड़ा बाएं चलें', 'slight right': 'थोड़ा दाएं चलें',
      'sharp left': 'तेज़ बाएं मुड़ें', 'sharp right': 'तेज़ दाएं मुड़ें', 'uturn': 'यू-टर्न लें', 'straight': 'सीधे चलते रहें',
      'keepl': 'बाईं ओर रहें', 'keepr': 'दाईं ओर रहें', 'round': 'गोल चक्कर पर {n} नंबर निकास लें', 'round0': 'गोल चक्कर में जाएं',
      'arrive': 'आप अपनी मंज़िल पर पहुँच जाएंगे', 'arrived': 'आप {p} पहुँच गए हैं',
      'flyover': 'फ्लाईओवर पर जाएं', 'service': 'सर्विस रोड लें', 'main': 'मुख्य सड़क पर ही रहें',
      'onto': '', 'reroute': 'नया रास्ता खोजा जा रहा है', 'faster': 'तेज़ रास्ता मिला',
      'slow': 'धीरे चलें। गति सीमा {n} है', 'start': '{p} के लिए नेविगेशन शुरू',
      'breaker': 'आगे स्पीड ब्रेकर है', 'pothole': 'आगे गड्ढा है', 'police': 'आगे पुलिस जांच है',
      'accident': 'आगे दुर्घटना हुई है', 'flood': 'आगे सड़क पर पानी है', 'other': 'आगे खतरा है',
    },
  };

  /// A phrase in the chosen language, e.g. w('slow', n: '60').
  String w(String k, {String n = '', String p = '', String? lang}) {
    final t = _w[lang ?? this.lang]![k] ?? _w['en']![k] ?? '';
    return t.replaceAll('{n}', n).replaceAll('{p}', p);
  }

  String _dist(double m, String l) {
    if (m >= 950) {
      final km = (m / 1000);
      final s = km < 1.5 ? null : (km < 10 ? km.toStringAsFixed(1).replaceAll('.0', '') : km.round().toString());
      return s == null ? w('km1', lang: l) : w('km', n: s, lang: l);
    }
    final r = m >= 200 ? (m / 100).round() * 100 : (m / 50).round() * 50;
    return w('m', n: '${r < 50 ? 50 : r}', lang: l);
  }

  /// "In 300 metres, keep left and take the flyover onto NH 44".
  String turnPhrase(RStep s, double inM, {String? lang}) {
    final l = lang ?? this.lang;
    String act;
    if (s.y == 'arrive') {
      act = w('arrive', lang: l);
    } else if (s.y == 'roundabout' || s.y == 'rotary') {
      final ex = RegExp(r'exit (\d+)').firstMatch(s.x)?.group(1);
      act = ex != null ? w('round', n: ex, lang: l) : w('round0', lang: l);
    } else if (s.h.isNotEmpty) {
      // a fork with a flyover / service road: say which side, then which road
      final side = s.m.contains('left') ? w('keepl', lang: l) : (s.m.contains('right') ? w('keepr', lang: l) : '');
      act = [if (side.isNotEmpty) side, w(s.h, lang: l)].join(l == 'en' ? ' and ' : ', ');
    } else if (s.y == 'fork') {
      act = s.m.contains('left') ? w('keepl', lang: l) : (s.m.contains('right') ? w('keepr', lang: l) : w('straight', lang: l));
    } else {
      act = w(s.m.isNotEmpty ? s.m : 'straight', lang: l);
      if (act.isEmpty) act = w('straight', lang: l);
    }
    if (l == 'en') {
      final road = RegExp(r' onto (.+)$').firstMatch(s.x)?.group(1);
      if (road != null && road.length < 40 && s.y != 'arrive') act += w('onto', lang: l).replaceAll('{r}', road);
    }
    final head = inM <= 0 ? w('now', lang: l) : w('in', lang: l).replaceAll('{d}', _dist(inM, l));
    return '$head, $act';
  }
}
