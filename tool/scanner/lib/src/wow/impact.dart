// Feature 8: impact estimates (LOC saved, complexity removed, minutes saved).
// CLI: scan --impact
// Sorted: parent-relative imports precede sibling imports.
import '../round_to.dart'; // roundTo: tryParse-based rounding (replaces double.parse)
import 'common.dart';

/// Per-finding / total impact. Estimates are heuristics, labelled as such.
class Impact {
  Impact(this.locSaved, this.complexityRemoved, this.minutesSaved);
  final int locSaved;
  final int complexityRemoved;
  final double minutesSaved;
  Impact operator +(Impact o) => Impact(
        locSaved + o.locSaved,
        complexityRemoved + o.complexityRemoved,
        minutesSaved + o.minutesSaved,
      );
  Map<String, dynamic> toJson() => <String, dynamic>{
        'locSaved': locSaved,
        'complexityRemoved': complexityRemoved,
        'minutesSaved': roundTo(minutesSaved, 1),
      };
}

final RegExp _branch = RegExp(
  r'\b(?:if|for|while|case|catch)\b|&&|\|\||\?\?|\s\?\s',
);

/// Counts decision points (cyclomatic-ish) in [code].
int branchCount(String code) => _branch.allMatches(code).length;

/// Minutes: reading+reviewing 0.25 min/LOC, plus 1.5 min per decision point
/// that no longer needs reasoning/testing; 0.5 min floor per replaced site.
const double minutesPerLoc = 0.25;
const double minutesPerBranch = 1.5;

/// Impact of one finding. Uses the fix edits' newText as the replacement size
/// when present; otherwise assumes a 1-line replacement.
Impact impactOf(Finding f) {
  if (f['kind'] == 'duplicate' || f['kind'] == 'near-duplicate') {
    // Extracting a clone saves all but one copy; handled by clusterImpact.
    return Impact(0, 0, 0);
  }
  final int before = findingLoc(f);
  int afterLines = 1;
  String after = '';
  final Map<dynamic, dynamic>? fix = f['fix'] as Map?;
  final List<dynamic>? edits = fix?['edits'] as List<dynamic>?;
  if (edits != null && edits.isNotEmpty) {
    after = edits
        .map((dynamic e) => (e as Map)['newText'] as String? ?? '')
        .join('\n');
    afterLines = after.isEmpty ? 0 : '\n'.allMatches(after).length + 1;
  }
  final int loc = before - afterLines;
  final int cx =
      branchCount((f['snippet'] as String?) ?? '') - branchCount(after);
  final int cxPos = cx < 0 ? 0 : cx;
  final int locPos = loc < 0 ? 0 : loc;
  final double min = locPos * minutesPerLoc + cxPos * minutesPerBranch;
  return Impact(locPos, cxPos, min < 0.5 ? 0.5 : min);
}

/// Impact of extracting a clone cluster of [occurrences] copies of [loc] lines
/// into one helper: (occurrences-1)*loc lines saved (call sites stay 1 line each).
Impact clusterImpact(int occurrences, int loc, {int branches = 0}) {
  final int saved = (occurrences - 1) * loc - occurrences;
  return Impact(
    saved < 0 ? 0 : saved,
    (occurrences - 1) * branches,
    ((occurrences - 1) * loc) * minutesPerLoc +
        (occurrences - 1) * branches * minutesPerBranch,
  );
}

/// Total impact over [findings], optionally only `fix.safety == safe`.
Impact totalImpact(List<Finding> findings, {bool safeOnly = false}) {
  Impact t = Impact(0, 0, 0);
  for (final Finding f in findings) {
    if (safeOnly && (f['fix'] as Map?)?['safety'] != 'safe') continue;
    t = t + impactOf(f);
  }
  return t;
}

/// Groups impact by ruleId, highest minutes first.
List<MapEntry<String, Impact>> impactByRule(List<Finding> findings) {
  final Map<String, Impact> m = <String, Impact>{};
  for (final Finding f in findings) {
    final String k = (f['ruleId'] as String?) ?? 'unknown';
    m[k] = (m[k] ?? Impact(0, 0, 0)) + impactOf(f);
  }
  return m.entries.toList()
    ..sort(
      (MapEntry<String, Impact> a, MapEntry<String, Impact> b) =>
          b.value.minutesSaved.compareTo(a.value.minutesSaved),
    );
}
