/// Hierarchy flattener and builder from flat list with parent ids — roadmap #556, #557.
library;

/// Node with id and optional parentId for tree building.
class HierarchyUtils {
  /// Creates a node with the given [id] and optional [parentId] (null for a
  /// root node).
  /// Audited: 2026-06-12 11:26 EDT
  const HierarchyUtils(String id, [String? parentId]) : _id = id, _parentId = parentId;
  final String _id;

  /// Unique node identifier.
  /// Audited: 2026-06-12 11:26 EDT
  String get id => _id;
  final String? _parentId;

  /// Parent node id; null for roots.
  /// Audited: 2026-06-12 11:26 EDT
  String? get parentId => _parentId;

  @override
  String toString() => 'HierarchyUtils(id: $_id, parentId: ${_parentId ?? ''})';
}

/// Flattens tree: [nodes] has (id, parentId). Returns list of (id, level). Root level = 0.
///
/// The order is depth-first pre-order. Roots follow their order in [nodes];
/// siblings follow the order in which their ids first appear in [nodes]. A node
/// is a root when its parentId is null, empty, or names an id absent from
/// [nodes].
///
/// Exact duplicates (same id and same parent) are collapsed into one node,
/// except that a root listed more than once is emitted, with its subtree, once
/// per listing. The walk is iterative, so deep chains do not overflow the stack.
///
/// Throws [ArgumentError], naming the offending ids, when:
/// - one id is listed with different parents (null and `''` are the same
///   "no parent" value);
/// - any node cannot be reached from a root: a parent cycle, a self-parent, or a
///   descendant of either.
///
/// Example:
/// ```dart
/// flattenHierarchy(<HierarchyUtils>[
///   const HierarchyUtils('a', 'root'),
///   const HierarchyUtils('root'),
/// ]); // [('root', 0), ('a', 1)]
/// ```
/// Audited: 2026-06-12 11:26 EDT
List<(String, int)> flattenHierarchy(List<HierarchyUtils> nodes) {
  final Map<String, String?> parents = _uniqueParents(nodes);
  // Roots are taken from [nodes], not from the map, to keep the caller's root
  // order. A parent that is not a known id makes the node a root, so an orphan
  // (dangling parentId) and its subtree are not lost.
  final List<String> roots = <String>[
    for (final HierarchyUtils node in nodes)
      if (!parents.containsKey(parents[node.id])) node.id,
  ];
  final List<(String, int)> out = _preOrder(roots, _childrenByParent(parents));
  // A cycle has no root to enter it from, so it must be detected after the walk.
  _throwIfUnreached(parents.keys, out);
  return out;
}

/// Maps each id to its parent (`''` normalized to null), rejecting an id that is
/// listed with two different parents because keeping either one would silently
/// discard the other.
Map<String, String?> _uniqueParents(List<HierarchyUtils> nodes) {
  final Map<String, String?> parents = <String, String?>{};
  // A set, so an id that conflicts several times is named once.
  final Set<String> conflicts = <String>{};
  for (final HierarchyUtils node in nodes) {
    final String? raw = node.parentId;
    // Null and empty both mean "no parent", so they must compare as equal.
    final String? parent = raw == null || raw.isEmpty ? null : raw;
    // containsKey separates "not seen yet" from "seen as a root" (null value).
    if (parents.containsKey(node.id) && parents[node.id] != parent) conflicts.add(node.id);
    parents[node.id] = parent;
  }
  // Collected first and thrown once, so the caller sees every bad id together.
  if (conflicts.isNotEmpty) {
    throw ArgumentError('ids listed with different parents: ${conflicts.join(', ')}', 'nodes');
  }
  return parents;
}

/// Inverts [parents] into parent -> child ids in one pass, so the walk does not
/// rescan every node for each parent (previously O(n^2)).
Map<String, List<String>> _childrenByParent(Map<String, String?> parents) {
  final Map<String, List<String>> children = <String, List<String>>{};
  for (final MapEntry<String, String?> entry in parents.entries) {
    final String? parent = entry.value;
    // Nodes without a parent are nobody's child.
    if (parent != null) (children[parent] ??= <String>[]).add(entry.key);
  }
  return children;
}

/// Depth-first pre-order walk from [roots] using an explicit stack, because
/// recursion depth would equal the tree height and a long chain could overflow.
List<(String, int)> _preOrder(List<String> roots, Map<String, List<String>> children) {
  final List<(String, int)> out = <(String, int)>[];
  // Pushed in reverse so that the first root is popped first.
  final List<(String, int)> stack = <(String, int)>[
    for (final String id in roots.reversed) (id, 0),
  ];
  while (stack.isNotEmpty) {
    final (String id, int level) = stack.removeLast();
    out.add((id, level));
    final List<String> kids = children[id] ?? const <String>[];
    // Reversed for the same reason as the roots: keeps sibling order.
    stack.addAll(kids.reversed.map((String kid) => (kid, level + 1)));
  }
  return out;
}

/// Throws if any of [ids] is missing from the walk result [out]. Without this,
/// cycle members and their descendants vanish from the output with no signal.
void _throwIfUnreached(Iterable<String> ids, List<(String, int)> out) {
  final Set<String> reached = <String>{for (final (String id, int _) in out) id};
  final List<String> unreached = ids.where((String id) => !reached.contains(id)).toList();
  // Anything left over has a parent chain that never ends at a root.
  if (unreached.isNotEmpty) {
    throw ArgumentError(
      'ids unreachable from any root (parent cycle): ${unreached.join(', ')}',
      'nodes',
    );
  }
}

/// Builds a parent map from a flat list: id -> parentId.
///
/// Parent ids are copied as given and nothing is validated: a root keeps null or
/// `''` (whichever it was created with), dangling parents and cycles are kept,
/// and for a repeated id the last entry wins.
/// Audited: 2026-06-12 11:26 EDT
Map<String, String?> hierarchyFromParentIds(List<HierarchyUtils> nodes) => {
  // A map literal gives the documented last-entry-wins rule for repeated ids.
  for (final n in nodes) n.id: n.parentId,
};
