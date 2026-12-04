// Coverage for validateHierarchy, the non-throwing counterpart of
// flattenHierarchy.
import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/graph/hierarchy_utils.dart';

void main() {
  group('validateHierarchy', () {
    test('should report empty input as valid', () {
      expect(validateHierarchy(<HierarchyUtils>[]).isValid, isTrue);
    });

    test('should report orphans and exact duplicates as valid', () {
      final HierarchyValidation result = validateHierarchy(<HierarchyUtils>[
        const HierarchyUtils('r'),
        const HierarchyUtils('r', ''),
        const HierarchyUtils('c', 'r'),
        const HierarchyUtils('c', 'r'),
        const HierarchyUtils('o', 'ghost'),
      ]);
      expect(result.isValid, isTrue);
    });

    test('should separate cycle members, self-parents and descendants in input order', () {
      // Descendants are listed before the loops they hang from.
      final HierarchyValidation result = validateHierarchy(<HierarchyUtils>[
        const HierarchyUtils('d2', 'd1'),
        const HierarchyUtils('d1', 'b'),
        const HierarchyUtils('b', 'a'),
        const HierarchyUtils('xc', 'x'),
        const HierarchyUtils('x', 'x'),
        const HierarchyUtils('a', 'b'),
        const HierarchyUtils('r'),
        const HierarchyUtils('q', 'p'),
        const HierarchyUtils('p', 'q'),
      ]);
      expect(result.isValid, isFalse);
      expect(result.cycleIds, <String>['b', 'a', 'q', 'p']);
      expect(result.selfParentIds, <String>['x']);
      expect(result.cycleDescendantIds, <String>['d2', 'd1', 'xc']);
      expect(result.conflictingIds, isEmpty);
    });

    test('should name conflicting ids once each, ordered by first appearance', () {
      final HierarchyValidation result = validateHierarchy(<HierarchyUtils>[
        const HierarchyUtils('c'),
        const HierarchyUtils('d'),
        const HierarchyUtils('d', 'c'),
        const HierarchyUtils('c', 'd'),
        const HierarchyUtils('c', 'd'),
      ]);
      expect(result.isValid, isFalse);
      expect(result.conflictingIds, <String>['c', 'd']);
      // The first listed parents make both roots, so no cycle is reported.
      expect(result.cycleIds, isEmpty);
    });

    test('should use the first listed parent of a conflicting id for reachability', () {
      final HierarchyValidation result = validateHierarchy(<HierarchyUtils>[
        const HierarchyUtils('s', 's'),
        const HierarchyUtils('s'),
      ]);
      expect(result.conflictingIds, <String>['s']);
      expect(result.selfParentIds, <String>['s']);
    });

    test('should depend on input order when an id has conflicting parents', () {
      const HierarchyUtils asRoot = HierarchyUtils('s');
      const HierarchyUtils asSelf = HierarchyUtils('s', 's');
      expect(validateHierarchy(<HierarchyUtils>[asRoot, asSelf]).selfParentIds, isEmpty);
      expect(validateHierarchy(<HierarchyUtils>[asSelf, asRoot]).selfParentIds, <String>['s']);
    });

    test('should return unmodifiable lists', () {
      final HierarchyValidation result = validateHierarchy(<HierarchyUtils>[]);
      expect(() => result.cycleIds.add('z'), throwsUnsupportedError);
      expect(() => result.selfParentIds.add('z'), throwsUnsupportedError);
      expect(() => result.cycleDescendantIds.add('z'), throwsUnsupportedError);
      expect(() => result.conflictingIds.add('z'), throwsUnsupportedError);
    });

    test('should name every list in toString', () {
      expect(
        validateHierarchy(<HierarchyUtils>[const HierarchyUtils('x', 'x')]).toString(),
        'HierarchyValidation(conflictingIds: [], cycleIds: [], '
        'selfParentIds: [x], cycleDescendantIds: [])',
      );
    });

    // Generous limit: it only catches a stall such as a quadratic step.
    test(
      'should classify a very long cycle with a long tail',
      timeout: const Timeout(Duration(minutes: 2)),
      () {
        // Large enough to expose a recursive or quadratic loop search.
        const int size = 100000;
        final HierarchyValidation result = validateHierarchy(<HierarchyUtils>[
          for (int i = size - 1; i > 0; i--) HierarchyUtils('t$i', 't${i - 1}'),
          const HierarchyUtils('t0', 'c0'),
          for (int i = 0; i < size; i++) HierarchyUtils('c$i', 'c${(i + 1) % size}'),
        ]);
        expect(result.cycleIds.length, size);
        expect(result.cycleDescendantIds.length, size);
      },
    );
  });
}
