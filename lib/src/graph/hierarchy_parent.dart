/// Package-internal parent normalization for the hierarchy utilities. It is not
/// exported: adding a member to HierarchyUtils instead would break classes that
/// implement it.
library;

import '../../graph/hierarchy_utils.dart';

/// Holder for the parent rules shared by flattening, validation and repair.
/// Static methods, so the helpers do not enter the public function catalog.
abstract final class HierarchyParent {
  /// The parent of [node] with `''` replaced by null, since both mean "no
  /// parent". Reads the public getter so that overrides of it are honored.
  static String? of(HierarchyUtils node) {
    final String? raw = node.parentId;
    // An empty string is a second spelling of "no parent".
    return raw == null || raw.isEmpty ? null : raw;
  }

  /// Maps each id, in first-appearance order, to its first listed parent. Every
  /// id later listed with a different parent is added to [conflicts] if given.
  static Map<String, String?> firstListed(List<HierarchyUtils> nodes, [Set<String>? conflicts]) {
    final Map<String, String?> parents = <String, String?>{};
    for (final HierarchyUtils node in nodes) {
      final String? parent = of(node);
      // containsKey separates "not seen yet" from "seen as a root" (null value).
      if (!parents.containsKey(node.id)) {
        parents[node.id] = parent;
      } else if (parents[node.id] != parent) {
        // Neither parent can be trusted over the other, so the id is reported.
        conflicts?.add(node.id);
      }
    }
    return parents;
  }
}
