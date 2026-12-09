import 'package:flutter_map_app/core/models.dart';
import 'package:flutter_map_app/core/util.dart';
import 'package:flutter_map_app/services/opening_hours.dart';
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
}
