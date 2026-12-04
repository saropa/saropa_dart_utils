// Coverage for the package-internal parent rules.
import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/graph/hierarchy_utils.dart';
import 'package:saropa_dart_utils/src/graph/hierarchy_parent.dart';

void main() {
  group('HierarchyParent', () {
    test('should treat an empty parent as no parent', () {
      expect(HierarchyParent.of(const HierarchyUtils('a', '')), isNull);
      expect(HierarchyParent.of(const HierarchyUtils('a', ' ')), ' ');
    });

    test('should keep the first listed parent and report conflicting ids', () {
      final Set<String> conflicts = <String>{};
      final Map<String, String?> parents = HierarchyParent.firstListed(<HierarchyUtils>[
        const HierarchyUtils('c', 'r'),
        const HierarchyUtils('r'),
        const HierarchyUtils('c', 's'),
        const HierarchyUtils('r', ''),
      ], conflicts);
      expect(parents, <String, String?>{'c': 'r', 'r': null});
      expect(conflicts, <String>{'c'});
    });
  });
}
