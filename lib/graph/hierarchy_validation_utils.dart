/// Non-throwing check for parent-id hierarchies: cycles, self-parents and
/// conflicting parents.
library;

import 'package:meta/meta.dart';

import '../src/graph/hierarchy_parent.dart';
import 'hierarchy_utils.dart';

/// Problem ids found by [validateHierarchy].
///
/// Every list is unmodifiable, holds each id once, and is ordered by the first
/// appearance of the id in the input. The three unreachable lists never share an
/// id; an id in [conflictingIds] can also be in one of them.
@immutable
class HierarchyValidation {
  // Private: a result is only meaningful when produced by the detection pass.
  HierarchyValidation._(List<String> conflicts, _Unreachable unreachable)
    // Copied into unmodifiable lists so a shared result cannot be altered.
    : conflictingIds = List<String>.unmodifiable(conflicts),
      cycleIds = List<String>.unmodifiable(unreachable.cycle),
      selfParentIds = List<String>.unmodifiable(unreachable.selfParent),
      cycleDescendantIds = List<String>.unmodifiable(unreachable.descendant);

  /// Ids listed with different parents (null and `''` are the same value).
  final List<String> conflictingIds;

  /// Ids on a parent cycle of two or more nodes.
  final List<String> cycleIds;

  /// Ids that name themselves as parent.
  final List<String> selfParentIds;

  /// Ids that are on no cycle but descend from a cycle or a self-parent, and so
  /// cannot be reached from any root.
  final List<String> cycleDescendantIds;

  /// True when [flattenHierarchy] accepts the same input without throwing.
  bool get isValid =>
      conflictingIds.isEmpty &&
      cycleIds.isEmpty &&
      selfParentIds.isEmpty &&
      cycleDescendantIds.isEmpty;

  // Lists every field so a failed check can be logged or asserted on directly.
  @override
  String toString() =>
      'HierarchyValidation(conflictingIds: $conflictingIds, cycleIds: $cycleIds, '
      'selfParentIds: $selfParentIds, cycleDescendantIds: $cycleDescendantIds)';
}

/// Checks [nodes] for the problems that make [flattenHierarchy] throw, and
/// returns them instead of throwing. Runs in O(n).
///
/// Ids are matched as described on [flattenHierarchy]. For an id listed with
/// different parents, the first listed parent is the one used to decide
/// reachability. The cycle, self-parent and descendant lists therefore depend on
/// input order when there are conflicts: reordering the conflicting rows can
/// change them.
///
/// Example:
/// ```dart
/// final HierarchyValidation result = validateHierarchy(<HierarchyUtils>[
///   const HierarchyUtils('a', 'b'),
///   const HierarchyUtils('b', 'a'),
///   const HierarchyUtils('c', 'b'),
///   const HierarchyUtils('x', 'x'),
/// ]);
/// result.isValid; // false
/// result.cycleIds; // ['a', 'b']
/// result.cycleDescendantIds; // ['c']
/// result.selfParentIds; // ['x']
/// ```
HierarchyValidation validateHierarchy(List<HierarchyUtils> nodes) {
  final Set<String> conflicts = <String>{};
  final Map<String, String?> parents = HierarchyParent.firstListed(nodes, conflicts);
  return HierarchyValidation._(
    // Filtered from the keys so ids are ordered by first appearance, not by
    // where the conflict happened to be noticed.
    parents.keys.where(conflicts.contains).toList(),
    _classify(parents, _traceAll(parents)),
  );
}

/// Unreachable ids split by the reason they cannot be reached.
typedef _Unreachable = ({List<String> cycle, List<String> selfParent, List<String> descendant});

/// What the parent chains showed: whether each id reaches a root, and which ids
/// lie on a loop.
typedef _Trace = ({Map<String, bool> rooted, Set<String> looped});

/// Follows the parent chain of every id in [parents].
_Trace _traceAll(Map<String, String?> parents) {
  final _Trace trace = (rooted: <String, bool>{}, looped: <String>{});
  for (final String id in parents.keys) {
    _traceChain(id, parents, trace);
  }
  return trace;
}

/// Climbs from [start] until the chain leaves the known ids, meets an id already
/// decided, or bites its own tail, then records the verdict for the whole path.
/// Each id is climbed once overall, which keeps the search O(n) without
/// recursion.
void _traceChain(String start, Map<String, String?> parents, _Trace trace) {
  // A set literal keeps insertion order, so it also serves as the path.
  final Set<String> path = <String>{};
  String? id = start;
  // A null id is a root's missing parent; testing it also promotes id for add().
  while (id != null && parents.containsKey(id) && !trace.rooted.containsKey(id) && path.add(id)) {
    id = parents[id];
  }
  final bool isNewLoop = path.contains(id);
  // Only the tail from the repeated id is the loop; what precedes it hangs off.
  if (isNewLoop) trace.looped.addAll(path.skipWhile((String step) => step != id));
  // Otherwise inherit an earlier verdict; no verdict means the chain left the
  // known ids, which is what makes a root.
  final bool isRooted = !isNewLoop && (trace.rooted[id] ?? true);
  for (final String step in path) {
    trace.rooted[step] = isRooted;
  }
}

/// Splits the ids that reach no root into cycle members, self-parents and
/// descendants, each in first-seen order.
_Unreachable _classify(Map<String, String?> parents, _Trace trace) {
  final List<String> unreached = parents.keys
      .where((String id) => trace.rooted[id] == false)
      .toList();

  /// A self-parent is a loop of one; it is reported apart from longer cycles.
  bool isSelf(String id) => parents[id] == id;
  return (
    cycle: unreached.where((String id) => trace.looped.contains(id) && !isSelf(id)).toList(),
    selfParent: unreached.where(isSelf).toList(),
    descendant: unreached.where((String id) => !trace.looped.contains(id)).toList(),
  );
}
