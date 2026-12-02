import 'package:saropa_scan/src/match/matcher.dart';
import 'package:test/test.dart';

void main() {
  group('hasRiskyRegexShape quantifier bounds', () {
    test('should treat an int-overflowing {n} as a literal brace, not throw',
        () {
      // WHY: int.parse used to throw here; the quantifier is now left unapplied,
      // so the group is not repeated and is not flagged.
      expect(hasRiskyRegexShape('(a|aa){99999999999999999999}'), isFalse);
    });

    test('should still apply a normal {2,3} quantifier', () {
      // WHY: proves the fix did not disable quantifier parsing; a repeated
      // group with overlapping alternatives is the risky shape.
      expect(hasRiskyRegexShape('(a|aa){2,3}'), isTrue);
    });
  });
}
