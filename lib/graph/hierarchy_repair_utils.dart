/// Repair for parent-id hierarchies that [validateHierarchy] rejects.
library;

import '../src/graph/hierarchy_parent.dart';
import 'hierarchy_utils.dart';

/// How [repairHierarchy] breaks a parent cycle of two or more nodes.
enum HierarchyCycleBreak {
  /// Every member of the cycle loses its parent and becomes a root.
  everyMember,

  /// Only the member appearing first in the input loses its parent; the others
  /// keep theirs and so hang below it.
  singleLink,
}

/// Returns a cleaned copy of [nodes] that [validateHierarchy] reports as valid
/// and [flattenHierarchy] accepts. [nodes] is not modified. Runs in O(n).
///
/// The result holds one node per id, in order of first appearance, with:
/// - the first listed parent for an id listed with different parents, so the
///   outcome depends on input order when there are conflicts;
/// - no parent for a self-parent, which makes it a root;
/// - cycles broken as [cycleBreak] says: by default every member becomes a root,
///   while [HierarchyCycleBreak.singleLink] makes only the first appearing member
///   of each cycle a root;
/// - the parent kept for a descendant of a cycle or self-parent, so its subtree
///   stays together. Unknown parent ids are also kept, because such a node is
///   already treated as a root.
///
/// A node that needs no change is the original object, so subclass instances
/// survive. A node whose parent had to be removed is replaced by a plain
/// [HierarchyUtils]; any subclass type or extra state of that one is not carried
/// over.
///
/// Example:
/// ```dart
/// repairHierarchy(<HierarchyUtils>[
///   const HierarchyUtils('a', 'b'),
///   const HierarchyUtils('b', 'a'),
///   const HierarchyUtils('c', 'b'),
/// ]); // a (root), b (root), c (parent b)
///
/// repairHierarchy(<HierarchyUtils>[
///   const HierarchyUtils('a', 'b'),
///   const HierarchyUtils('b', 'a'),
/// ], cycleBreak: HierarchyCycleBreak.singleLink); // a (root), b (parent a)
/// ```
List<HierarchyUtils> repairHierarchy(
  List<HierarchyUtils> nodes, {
  HierarchyCycleBreak cycleBreak = HierarchyCycleBreak.everyMember,
}) {
  final Set<String> detached = _idsToDetach(nodes, cycleBreak);
  final Set<String> seen = <String>{};
  return <HierarchyUtils>[
    for (final HierarchyUtils node in nodes)
      // Only the first listing of an id is kept, which collapses duplicates and
      // settles conflicts the same way the validation judged them.
      if (seen.add(node.id))
        // A new object only where the parent link has to be cut.
        detached.contains(node.id) ? HierarchyUtils(node.id) : node,
  ];
}

/// The ids whose parent link must be removed so that no loop remains. Removing
/// them also makes every descendant of a loop reachable again.
Set<String> _idsToDetach(List<HierarchyUtils> nodes, HierarchyCycleBreak cycleBreak) {
  final HierarchyValidation problems = validateHierarchy(nodes);
  final Iterable<String> fromCycles = switch (cycleBreak) {
    HierarchyCycleBreak.everyMember => problems.cycleIds,
    HierarchyCycleBreak.singleLink => _firstOfEachCycle(nodes, problems.cycleIds),
  };
  // A self-parent has just one link, so both choices cut it.
  return <String>{...fromCycles, ...problems.selfParentIds};
}

/// Picks one id per cycle. [cycleIds] is in first-appearance order, so the first
/// id met of any cycle is the member that appears first in the input.
List<String> _firstOfEachCycle(List<HierarchyUtils> nodes, List<String> cycleIds) {
  // The first listed parent wins, matching how the cycles were detected.
  final Map<String, String?> parents = HierarchyParent.firstListed(nodes);
  final Set<String> covered = <String>{};
  final List<String> chosen = <String>[];
  for (final String start in cycleIds) {
    // Already covered means an earlier member of the same cycle was chosen.
    if (covered.contains(start)) continue;
    chosen.add(start);
    String? id = start;
    // Go once around the loop; add() fails on returning to the start. Each id is
    // on only one cycle, so the total work stays linear.
    while (id != null && covered.add(id)) {
      id = parents[id];
    }
  }
  return chosen;
}
