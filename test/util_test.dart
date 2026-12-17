import 'package:flutter_map_app/core/models.dart';
import 'package:flutter_map_app/core/place_types.dart';
import 'package:flutter_map_app/services/budget.dart';
import 'package:flutter_map_app/core/util.dart';
import 'package:flutter_map_app/core/validate.dart';
import 'package:flutter_map_app/services/google_map.dart';
import 'package:flutter_map_app/services/local_services.dart';
import 'package:flutter_map_app/services/opening_hours.dart';
import 'package:flutter_map_app/services/road_in.dart';
import 'package:flutter_map_app/ui/google_ui.dart';
import 'package:flutter_map_app/services/video_access.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('osa (typo distance)', () {
    test('same word', () => expect(osa('madurai', 'madurai', 2), 0));
    test('one letter wrong / missing / swapped', () {
      expect(osa('madurai', 'madurei', 2), 1);
      expect(osa('madurai', 'madrai', 2), 1);
      expect(osa('madurai', 'maduari', 2), 1);
    });
    test('too far stops early', () => expect(osa('ooty', 'kodaikanal', 2), 3));
  });

  group('deepHash', () {
    test('same content, same hash', () {
      expect(deepHash({'a': [1, 2, {'b': 'x'}]}), deepHash({'a': [1, 2, {'b': 'x'}]}));
    });
    test('different content, different hash', () {
      expect(deepHash({'a': [1, 2]}) == deepHash({'a': [2, 1]}), isFalse);
    });
  });

  group('errMsg', () {
    test('strings and our errors are shown as they are', () {
      expect(errMsg('No internet', 'x'), 'No internet');
      expect(errMsg(const ServerErr('Admins only.', 200), 'x'), 'Admins only.');
      expect(errMsg(const NetErr('Could not reach the server.'), 'x'), 'Could not reach the server.');
    });
    test('anything else gets the fallback', () => expect(errMsg(StateError('boom'), 'Try again.'), 'Try again.'));
  });

  group('VideoTicket', () {
    test('valid only with a token and before it expires', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      expect(VideoTicket('abc.def', now + 60000).valid, isTrue);
      expect(VideoTicket('abc.def', now - 1).valid, isFalse);
      expect(VideoTicket('', now + 60000).valid, isFalse);
    });
  });

  group('Trip', () {
    test('rev survives a save and load', () {
      final t = Trip()
        ..id = 't1'
        ..name = 'Ooty'
        ..rev = 7
        ..updated = 123;
      final back = Trip.fromJson(t.toJson());
      expect(back.rev, 7);
      expect(back.updated, 123);
      expect(Trip.fromJson((Trip()
            ..id = 'd'
            ..deleted = true
            ..rev = 3)
          .toJson()).rev, 3);
    });
  });

  group('opening hours', () {
    test('days not mentioned are closed', () {
      final h = Hours.parse('Tu-Su 09:30-17:30')!;
      expect(h.text(DateTime(2026, 12, 7)), 'Closed'); // a Monday
      expect(h.text(DateTime(2026, 12, 8)), '9:30–17:30');
    });
    test('24/7', () => expect(Hours.parse('24/7')!.text(DateTime(2026, 12, 9)), 'Open 24 hours'));
  });

  group('place kinds', () {
    String k(String t, String n) => PlaceTypes.of(Place(n: n, a: 11.7, o: 78.2, t: t));
    test('from the category or the name', () {
      expect(k('attraction', "Lady's Seat"), 'viewpoint');
      expect(k('waterfall', 'Kiliyur Falls'), 'waterfall');
      expect(k('place_of_worship', 'St Mary Church'), 'temple');
      expect(k('museum', 'Tea Museum'), 'museum');
      expect(k('national_park', 'Mudumalai'), 'wildlife');
      expect(k('attraction', 'Yercaud Lake'), 'lake');
      expect(k('attraction', 'Something'), 'other');
    });
  });

  test('which Google map is shown for the app’s map settings', () {
    expect(GMap.kind('map', dark: false, hills: false), 'map');
    expect(GMap.kind('map', dark: false, hills: true), 'terrain');
    expect(GMap.kind('map', dark: true, hills: true), 'dark');
    expect(GMap.kind('sat', dark: true, hills: true), 'sat');
    expect(GMap.kind('hyb', dark: false, hills: false), 'hyb');
  });

  test('Google answers are read safely', () {
    final p = GPlace({'name': 'Baga Beach', 'rating': 4, 'count': 900, 'open': null, 'photos': [{'n': 'places/a/photos/b', 'by': 'Ravi'}]});
    expect(p.rating, 4.0);
    expect(p.open, isNull);
    expect(p.lat.isNaN, isTrue);
    expect(p.photos.single.by, 'Ravi');
    final r = GRoute({'min': 84, 'free': 80, 'km': 61.2, 'pts': [[9.98, 76.3], [10.3, 76.9], []]});
    expect(r.delay, 4);
    expect(r.pts.length, 2);
  });

  group('the chosen road decides which place comes first', () {
    const monkey = LL(10.535, 76.932), sholayar = LL(10.301, 76.921);
    const ghat = [LL(10.468, 76.962), LL(10.412, 76.951), LL(10.327, 76.955)];
    double off(LL g, LL p) => havLL(g, p) * 1.4;
    test('Kochi → Valparai from the north: Monkey Falls before Sholayar Dam', () {
      final r = RoadIn.of(const [LL(9.98, 76.30), LL(10.6, 76.5), LL(10.65, 76.8), LL(10.58, 76.99), ...ghat], 213, const [monkey, sholayar])!;
      expect(r.kmTo(monkey, off) + 20 < r.kmTo(sholayar, off), isTrue);
    });
    test('from the south (Athirappilly): Sholayar Dam before Monkey Falls', () {
      final r = RoadIn.of(const [LL(9.98, 76.30), LL(10.30, 76.34), LL(10.29, 76.75), LL(10.301, 76.90), LL(10.327, 76.955)], 125,
          const [monkey, sholayar])!;
      expect(r.kmTo(sholayar, off) + 20 < r.kmTo(monkey, off), isTrue);
    });
    test('never more gates than asked, in driving order; nothing without a road', () {
      final ps = [for (var i = 0; i < 40; i++) LL(10 + i * .02, 76.5)];
      final r = RoadIn.of(const [LL(9.98, 76.30), LL(10.9, 76.6)], 120, ps)!;
      expect(r.gates.length, lessThanOrEqualTo(14));
      for (var i = 1; i < r.gates.length; i++) {
        expect(r.gates[i].$2, greaterThan(r.gates[i - 1].$2));
      }
      expect(RoadIn.of(const [LL(10, 76)], 0, ps), isNull);
    });
  });

  group('phone and vehicle numbers', () {
    test('mobile numbers', () {
      for (final s in ['9840012345', '98400 12345', '+91 98400-12345', '919840012345', '09840012345']) {
        expect(mobileNo(s), '9840012345', reason: s);
      }
      expect(mobileNo('+44 7700 900123'), '+447700900123');
      for (final s in ['', '12345', '5840012345', '98400123456', '98400abcde', '044 2222 3333']) {
        expect(mobileNo(s), isNull, reason: s);
      }
      expect(mobilesErr(''), '');
      expect(mobilesErr('9840012345, 123'), isNotEmpty);
      expect(mobilesTidy('98400 12345, +91 98400 54321,'), '9840012345, 9840054321');
      expect(officePhoneErr('0832 222 3333, 1800-425-4747'), '');
      expect(officePhoneErr('call me'), isNotEmpty);
    });
    test('registration numbers', () {
      expect(vehicleNo('ga03ab1234'), 'GA 03 AB 1234');
      expect(vehicleNo('TN-37-X-0012'), 'TN 37 X 0012');
      expect(vehicleNo('DL 3C AB 1234'), 'DL 3C AB 1234');
      expect(vehicleNo('22bh1234aa'), '22 BH 1234 AA');
      for (final s in ['', 'XX 03 AB 1234', 'GA 03 AB 123', 'GA AB 1234', 'GA 03 AB 0000', '1234']) {
        expect(vehicleNo(s), isNull, reason: s);
      }
      expect(vehicleErr(''), '');
    });
  });

  group('rentals, guides and gate passes', () {
    test('opening hours, closed days and past midnight', () {
      final s = LocalSvc(opens: '09:00', closes: '20:00', closed: {7});
      expect(s.openAt(DateTime(2026, 12, 7, 10)), isTrue); // a Monday
      expect(s.openAt(DateTime(2026, 12, 7, 20)), isFalse);
      expect(s.openAt(DateTime(2026, 12, 6, 10)), isFalse); // Sunday
      expect(s.hoursText, '9:00 am – 8:00 pm · closed Sun');
      final n = LocalSvc(opens: '18:00', closes: '02:00', closed: {7});
      expect(n.openAt(DateTime(2026, 12, 6, 1)), isTrue); // Saturday night
      expect(n.openAt(DateTime(2026, 12, 7, 1)), isFalse); // Sunday night
      expect(LocalSvc(opens: '00:00', closes: '24:00').openAt(DateTime(2026, 12, 7, 3)), isTrue);
      expect(LocalSvc().openAt(DateTime(2026, 12, 7, 3)), isNull);
    });
    test('phone and WhatsApp links', () {
      expect(LocalSvc.telUrl('+91 98400 12345'), 'tel:+919840012345');
      expect(LocalSvc.waUrl('98400 12345'), 'https://wa.me/919840012345');
      expect(LocalSvc.waUrl('09840012345'), 'https://wa.me/919840012345');
      expect(LocalSvc.waUrl('+44 7700 900123'), 'https://wa.me/447700900123');
    });
    test('which places of a trip need a pass', () {
      final falls = Place(n: 'Dudhsagar Falls', a: 15.3144, o: 74.3143), beach = Place(n: 'Baga Beach', a: 15.5553, o: 73.7517);
      final t = Trip()
        ..id = 't'
        ..name = 'Goa'
        ..lat = 15.4909
        ..lng = 73.8278
        ..dFrom = '2027-01-10'
        ..places = [falls, beach];
      LocalServices.i.setArea('test', [
        LocalSvc(id: 'p1', kind: 'pass', name: 'Jeep permit', area: 'Dudhsagar', lat: 15.32, lng: 74.32, daysBefore: 3),
        LocalSvc(id: 'r1', kind: 'rental', name: 'Goa Bikes', area: 'Goa', lat: 15.49, lng: 73.82, radiusKm: 30),
        LocalSvc(id: 'r2', kind: 'rental', name: 'Ooty Bikes', area: 'Ooty', lat: 11.41, lng: 76.7, radiusKm: 30),
      ]);
      final need = LocalServices.i.toBook(t);
      expect(need.length, 1);
      expect(need.first.at, ['Dudhsagar Falls']);
      expect(need.first.s.bookBy(t.dFrom), DateTime(2027, 1, 7));
      expect(LocalServices.i.needsPass(falls), isTrue);
      expect(LocalServices.i.needsPass(beach), isFalse);
      expect(LocalServices.i.forTrip(t, 'rental').map((s) => s.id), ['r1']);
      t.booked.add('p1');
      expect(LocalServices.i.toBook(t), isEmpty);
      expect(Trip.fromJson(t.toJson()).booked, ['p1']);
    });
  });

  group('trip spending', () {
    test('split equally: who pays whom', () {
      final st = Spend.settle({'Me': 3000, 'Ravi': 600}, ['Me', 'Ravi', 'Anu']);
      expect(st.length, 2);
      expect(st.every((x) => x.$2 == 'Me'), true);
      expect(st.fold<double>(0, (s, x) => s + x.$3), closeTo(1800, 1));
    });
    test('totals per kind and person', () {
      final t = Trip()
        ..spend = [
          Spend.make('fuel', 2000, 'Ravi', '', 0),
          Spend.make('lunch', 450, 'Me', '', 0),
          Spend.make('other', 300, 'Me', 'Jeep safari', 1),
        ];
      final s = Spend.sums(t);
      expect(s.total, 2750);
      expect(s.byWho['Me'], 750);
      expect(s.byCat['fuel'], 2000);
    });
  });
}
