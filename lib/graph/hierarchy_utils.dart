/// Hierarchy flattener and builder from flat list with parent ids — roadmap #556, #557.
library;

import '../src/graph/hierarchy_parent.dart';
import 'hierarchy_validation_utils.dart';

// Re-exported so that importing this file still gives the whole hierarchy API.
export 'hierarchy_repair_utils.dart';
export 'hierarchy_validation_utils.dart';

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
/// The order is depth-first pre-order. Roots, and siblings, follow the order in
/// which their ids first appear in [nodes].
///
/// Ids are matched by exact string comparison: case and whitespace are
/// significant, so `'a'`, `'A'` and `'a '` are three different ids. A node is a
/// root when its parentId is null, `''`, or names an id absent from [nodes] (a
/// whitespace-only parentId is not `''`, so it is matched like any other id).
///
/// Exact duplicates (same id and same parent, root or child) are collapsed into
/// one node. The walk is iterative, so deep chains do not overflow the stack.
///
/// Throws [ArgumentError], naming the offending ids, when:
/// - one id is listed with different parents (null and `''` are the same
///   "no parent" value);
/// - any node cannot be reached from a root: a parent cycle, a self-parent, or a
///   descendant of either.
///
/// Use [validateHierarchy] to get the same problems as data instead.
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
  _throwIfInvalid(nodes);
  // Valid input has one parent per id, so a repeated row cannot change a value,
  // and the keys keep first-seen order (a repeated root is walked only once).
  final Map<String, String?> parents = HierarchyParent.firstListed(nodes);
  // An unknown parent id also makes a root, so an orphan subtree is not lost.
  final List<String> roots = parents.keys
      .where((String id) => !parents.containsKey(parents[id]))
      .toList();
  return _preOrder(roots, _childrenByParent(parents));
}

/// Turns the problems found by [validateHierarchy] into an [ArgumentError].
void _throwIfInvalid(List<HierarchyUtils> nodes) {
  final HierarchyValidation result = validateHierarchy(nodes);
  // Conflicts are reported first: reachability depends on which parent is right.
  _throwIfAny(result.conflictingIds, 'ids listed with different parents');
  final Set<String> unreached = <String>{
    ...result.cycleIds,
    ...result.selfParentIds,
    ...result.cycleDescendantIds,
  };
  // Re-read from [nodes] so the three kinds are named together in input order.
  final Set<String> ordered = <String>{
    for (final HierarchyUtils node in nodes)
      if (unreached.contains(node.id)) node.id,
  };
  // Without this, cycle members and their descendants vanish with no signal.
  _throwIfAny(ordered.toList(), 'ids unreachable from any root (parent cycle)');
}

/// Throws an [ArgumentError] reading `problem: ids` unless [ids] is empty, so the
/// caller sees every bad id of one kind together.
void _throwIfAny(List<String> ids, String problem) {
  // An empty list means this kind of problem is absent.
  if (ids.isNotEmpty) throw ArgumentError('$problem: ${ids.join(', ')}', 'nodes');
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
