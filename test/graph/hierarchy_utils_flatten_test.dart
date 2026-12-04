// Ordering and malformed-input coverage for flattenHierarchy, kept apart from
// hierarchy_utils_test.dart so each file stays under the 200-line limit.
import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/graph/hierarchy_utils.dart';

void main() {
  // Pins the output order, which the children-map rewrite must not change.
  group('flattenHierarchy ordering', () {
    test('should be pre-order with roots and siblings in input order', () {
      // Children listed before their parents and interleaved across two trees.
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('b1', 'b'),
        const HierarchyUtils('a2', 'a'),
        const HierarchyUtils('b'),
        const HierarchyUtils('a1x', 'a1'),
        const HierarchyUtils('a'),
        const HierarchyUtils('a1', 'a'),
      ]);
      expect(result, <(String, int)>[
        ('b', 0),
        ('b1', 1),
        ('a', 0),
        ('a2', 1),
        ('a1', 1),
        ('a1x', 2),
      ]);
    });

    // Generous limit: it only catches a stall such as a quadratic step.
    test(
      'should handle a very deep chain without overflowing the stack',
      timeout: const Timeout(Duration(minutes: 2)),
      () {
        // Listed leaf first, so the whole depth is walked from the last entry.
        const int depth = 100000;
        final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
          for (int i = depth - 1; i > 0; i--) HierarchyUtils('$i', '${i - 1}'),
          const HierarchyUtils('0'),
        ]);
        expect(result.length, depth);
        expect(result.last, ('${depth - 1}', depth - 1));
      },
    );
  });

  // BUG-006: these inputs used to lose nodes without any signal.
  group('flattenHierarchy malformed input', () {
    // Matches an ArgumentError whose message names exactly the given id list.
    Matcher throwsNaming(String ids) => throwsA(
      isA<ArgumentError>().having((ArgumentError e) => e.message, 'message', endsWith(': $ids')),
    );

    test('should throw for a parent cycle, naming members and descendants', () {
      expect(
        () => flattenHierarchy(<HierarchyUtils>[
          const HierarchyUtils('r'),
          const HierarchyUtils('a', 'b'),
          const HierarchyUtils('b', 'a'),
          const HierarchyUtils('c', 'b'),
        ]),
        throwsNaming('a, b, c'),
      );
    });

    test('should throw for a self-parent node', () {
      expect(
        () => flattenHierarchy(<HierarchyUtils>[
          const HierarchyUtils('r'),
          const HierarchyUtils('x', 'x'),
        ]),
        throwsNaming('x'),
      );
    });

    test('should throw for duplicate ids with different parents, naming each once', () {
      expect(
        () => flattenHierarchy(<HierarchyUtils>[
          const HierarchyUtils('r'),
          const HierarchyUtils('s'),
          const HierarchyUtils('c', 'r'),
          const HierarchyUtils('c', 's'),
          const HierarchyUtils('c', 'r'),
          const HierarchyUtils('d'),
          const HierarchyUtils('d', 'r'),
        ]),
        throwsNaming('c, d'),
      );
    });

    test('should collapse an exact duplicate child', () {
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('r'),
        const HierarchyUtils('c', 'r'),
        const HierarchyUtils('c', 'r'),
      ]);
      expect(result, <(String, int)>[('r', 0), ('c', 1)]);
    });

    test('should collapse a repeated root, treating null and empty as equal', () {
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('r'),
        const HierarchyUtils('c', 'r'),
        const HierarchyUtils('r', ''),
      ]);
      expect(result, <(String, int)>[('r', 0), ('c', 1)]);
    });

    test('should order repeated roots by first appearance', () {
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('b'),
        const HierarchyUtils('a'),
        const HierarchyUtils('b'),
      ]);
      expect(result, <(String, int)>[('b', 0), ('a', 0)]);
    });
  });

  // Pins that ids are compared verbatim: no case folding and no trimming.
  group('flattenHierarchy id matching', () {
    test('should treat ids differing in case or whitespace as distinct', () {
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('a'),
        const HierarchyUtils('A'),
        const HierarchyUtils('a '),
        const HierarchyUtils('c', 'A'),
      ]);
      expect(result, <(String, int)>[('a', 0), ('A', 0), ('c', 1), ('a ', 0)]);
    });

    test('should treat a parent id differing in case or whitespace as unknown', () {
      // None of the parents matches 'p' exactly, so each child becomes a root.
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('p'),
        const HierarchyUtils('x', 'P'),
        const HierarchyUtils('y', ' p'),
        const HierarchyUtils('z', ' '),
      ]);
      expect(result, <(String, int)>[('p', 0), ('x', 0), ('y', 0), ('z', 0)]);
    });
  });

  // Guards the linear passes: a quadratic step would stall on input this wide.
  group('flattenHierarchy wide input', () {
    // Generous limit: it only catches a stall such as a quadratic step.
    test(
      'should handle many children and many repeated rows',
      timeout: const Timeout(Duration(minutes: 2)),
      () {
        const int width = 100000;
        final List<HierarchyUtils> children = <HierarchyUtils>[
          for (int i = 0; i < width; i++) HierarchyUtils('$i', 'r'),
        ];
        final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
          // The root repeated many times, then every child listed twice.
          for (int i = 0; i < width; i++) const HierarchyUtils('r'),
          ...children,
          ...children,
        ]);
        expect(result, <(String, int)>[('r', 0), for (int i = 0; i < width; i++) ('$i', 1)]);
      },
    );
  });
}
