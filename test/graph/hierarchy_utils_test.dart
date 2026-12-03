import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/graph/hierarchy_utils.dart';

void main() {
  group('HierarchyUtils (node)', () {
    test('constructor with parentId exposes id and parentId', () {
      const HierarchyUtils node = HierarchyUtils('child', 'root');
      expect(node.id, 'child');
      expect(node.parentId, 'root');
    });

    test('constructor without parentId yields null parentId (root)', () {
      const HierarchyUtils node = HierarchyUtils('root');
      expect(node.id, 'root');
      expect(node.parentId, isNull);
    });

    test('toString renders id and parentId', () {
      expect(const HierarchyUtils('a', 'b').toString(), 'HierarchyUtils(id: a, parentId: b)');
    });

    test('toString renders empty parentId for root', () {
      expect(const HierarchyUtils('a').toString(), 'HierarchyUtils(id: a, parentId: )');
    });
  });

  group('flattenHierarchy', () {
    test('flattens a two-level tree with correct levels', () {
      // root -> a, root -> b
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('root'),
        const HierarchyUtils('a', 'root'),
        const HierarchyUtils('b', 'root'),
      ]);
      // root first at level 0, then its children at level 1 (encounter order)
      expect(result, <(String, int)>[('root', 0), ('a', 1), ('b', 1)]);
    });

    test('flattens a three-level chain with increasing levels', () {
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('root'),
        const HierarchyUtils('mid', 'root'),
        const HierarchyUtils('leaf', 'mid'),
      ]);
      expect(result, <(String, int)>[('root', 0), ('mid', 1), ('leaf', 2)]);
    });

    test('multiple roots are each emitted at level 0', () {
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('r1'),
        const HierarchyUtils('r2'),
      ]);
      expect(result, <(String, int)>[('r1', 0), ('r2', 0)]);
    });

    test('single root node returns just itself at level 0', () {
      expect(
        flattenHierarchy(<HierarchyUtils>[const HierarchyUtils('only')]),
        <(String, int)>[('only', 0)],
      );
    });

    test('a node with a dangling parentId is not dropped (regression)', () {
      // 'b' references a parent that does not exist; it must still appear (as a
      // root) along with its child, not vanish from the output.
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('a'),
        const HierarchyUtils('b', 'ghost'),
        const HierarchyUtils('c', 'b'),
      ]);
      expect(result, contains(('b', 0)));
      expect(result, contains(('c', 1)));
      expect(result, contains(('a', 0)));
    });

    test('empty node list returns empty', () {
      expect(flattenHierarchy(<HierarchyUtils>[]), <(String, int)>[]);
    });

    test('empty-string parentId is treated as a root', () {
      // root detection uses (parentId ?? '').isEmpty, so '' counts as root.
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('r', ''),
        const HierarchyUtils('c', 'r'),
      ]);
      expect(result, <(String, int)>[('r', 0), ('c', 1)]);
    });
  });

  // Pins the output order, which the children-map rewrite must not change.
  group('flattenHierarchy ordering', () {
    test('is pre-order with roots and siblings in input order', () {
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

    test('handles a very deep chain without overflowing the stack', () {
      // Listed leaf first, so the whole depth is walked from the last entry.
      const int depth = 100000;
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        for (int i = depth - 1; i > 0; i--) HierarchyUtils('$i', '${i - 1}'),
        const HierarchyUtils('0'),
      ]);
      expect(result.length, depth);
      expect(result.last, ('${depth - 1}', depth - 1));
    });
  });

  // BUG-006: these inputs used to lose nodes without any signal.
  group('flattenHierarchy malformed input', () {
    // Matches an ArgumentError whose message names exactly the given id list.
    Matcher throwsNaming(String ids) => throwsA(
      isA<ArgumentError>().having((ArgumentError e) => e.message, 'message', endsWith(': $ids')),
    );

    test('throws for a parent cycle, naming members and descendants', () {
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

    test('throws for a self-parent node', () {
      expect(
        () => flattenHierarchy(<HierarchyUtils>[
          const HierarchyUtils('r'),
          const HierarchyUtils('x', 'x'),
        ]),
        throwsNaming('x'),
      );
    });

    test('throws for duplicate ids with different parents, naming each once', () {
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

    test('collapses an exact duplicate child', () {
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('r'),
        const HierarchyUtils('c', 'r'),
        const HierarchyUtils('c', 'r'),
      ]);
      expect(result, <(String, int)>[('r', 0), ('c', 1)]);
    });

    test('emits a repeated root once per listing, treating null and empty as equal', () {
      final List<(String, int)> result = flattenHierarchy(<HierarchyUtils>[
        const HierarchyUtils('r'),
        const HierarchyUtils('c', 'r'),
        const HierarchyUtils('r', ''),
      ]);
      expect(result, <(String, int)>[('r', 0), ('c', 1), ('r', 0), ('c', 1)]);
    });
  });

  group('hierarchyFromParentIds', () {
    test('builds id -> parentId map', () {
      final Map<String, String?> map = hierarchyFromParentIds(<HierarchyUtils>[
        const HierarchyUtils('root'),
        const HierarchyUtils('a', 'root'),
        const HierarchyUtils('b', 'a'),
      ]);
      expect(map, <String, String?>{'root': null, 'a': 'root', 'b': 'a'});
    });

    test('empty node list yields empty map', () {
      expect(hierarchyFromParentIds(<HierarchyUtils>[]), <String, String?>{});
    });

    test('single root maps id to null', () {
      expect(
        hierarchyFromParentIds(<HierarchyUtils>[const HierarchyUtils('x')]),
        <String, String?>{'x': null},
      );
    });
  });
}
