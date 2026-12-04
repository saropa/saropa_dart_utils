/// Dedupes library-clone findings against catalog findings and derives
/// candidate catalog rules from proven matches.
library;

// Sorted: parent-relative imports precede sibling imports.
import '../models.dart'
    show messageWithoutWhy; // corroboration ignores the reason text
import '../round_to.dart'; // roundTo: tryParse-based rounding (replaces double.parse)
import 'call_builder.dart';
import 'roundtrip.dart';
import 'util_index.dart';
import 'util_model.dart';
import '../json_access.dart';

/// Outcome of [mergeWithCatalog].
class MergeResult {
  MergeResult(
    this.libFindings,
    this.catalogFindings,
    this.corroborated,
    this.suppressed,
  );

  /// libmatch findings that no catalog finding covers.
  final List<Map<String, dynamic>> libFindings;

  /// Catalog findings; those a libmatch finding agrees with carry
  /// `corroboratedBy` and a raised confidence.
  final List<Map<String, dynamic>> catalogFindings;
  final int corroborated;
  final int suppressed;
}

bool _overlap(Map<String, dynamic> a, Map<String, dynamic> b) {
  if (a['file'] != b['file']) return false;
  // WHY: typed reader (json_access) instead of a raw literal-key cast; wrong/missing key -> FormatException, not TypeError.
  final ra = jsonReq<Map<String, dynamic>>(a, 'range');
  final rb = jsonReq<Map<String, dynamic>>(b, 'range');
  int key(Map<String, dynamic> r, String l, String c) =>
      (r[l] as int) * 100000 + (r[c] as int);
  final aStart = key(ra, 'startLine', 'startCol');
  final aEnd = key(ra, 'endLine', 'endCol');
  final bStart = key(rb, 'startLine', 'startCol');
  final bEnd = key(rb, 'endLine', 'endCol');
  return aStart < bEnd && bStart < aEnd;
}

/// Prefers catalog findings. A libmatch finding overlapping a catalog finding
/// is suppressed; when it recommends the same util member (named in the catalog
/// rule id, message or replacement) the catalog finding is marked corroborated
/// and its confidence raised by 0.03 (max 0.99).
MergeResult mergeWithCatalog(
  List<Map<String, dynamic>> catalog,
  List<Map<String, dynamic>> lib,
) {
  final byFile = <String, List<Map<String, dynamic>>>{};
  for (final c in catalog) {
    (byFile[jsonReq<String>(c, 'file')] ??= <Map<String, dynamic>>[]).add(c);
  }
  final out = <Map<String, dynamic>>[];
  final raised = <Map<String, dynamic>>{};
  var corroborated = 0;
  var suppressed = 0;
  for (final f in lib) {
    final ev =
        f['libmatch'] as Map<String, dynamic>? ?? const <String, dynamic>{};
    final util = ev['util'] as String? ?? '';
    final name =
        util.contains('.') ? util.substring(util.lastIndexOf('.') + 1) : util;
    Map<String, dynamic>? hit;
    for (final c in byFile[jsonReq<String>(f, 'file')] ??
        const <Map<String, dynamic>>[]) {
      if (_overlap(c, f)) {
        hit = c;
        break;
      }
    }
    if (hit == null) {
      out.add(f);
      continue;
    }
    suppressed++;
    final edits = ((hit['fix'] as Map?)?['edits'] as List?)
            ?.map((e) => (e as Map)['newText'])
            .join(' ') ??
        '';
    // The reason is excluded: a `why` that mentions another util by name
    // (e.g. "unlike X, ...") is not evidence that this finding recommends it.
    final msg = messageWithoutWhy(
      (hit['message'] as String?) ?? '',
      (hit['why'] as String?) ?? '',
    );
    final text = '${hit['ruleId']} $msg $edits';
    if (name.isNotEmpty &&
        RegExp('\\b${RegExp.escape(name)}\\b').hasMatch(text) &&
        raised.add(hit)) {
      corroborated++;
      hit['corroboratedBy'] = f['ruleId'];
      final c0 = ((hit['confidence'] as num?) ?? 0).toDouble();
      hit['confidence'] = roundTo((c0 + 0.03 > 0.99 ? 0.99 : c0 + 0.03), 3);
    }
  }
  return MergeResult(out, catalog, corroborated, suppressed);
}

/// Turns proven (safe, exact) matches into candidate catalog rules for human
/// review: expression-bodied utils without internal locals only.
List<Map<String, dynamic>> deriveCatalogEntries(
  UtilIndex index,
  List<Map<String, dynamic>> findings,
) {
  final byId = <String, int>{};
  for (final f in findings) {
    final ev = f['libmatch'] as Map<String, dynamic>?;
    final fix = f['fix'] as Map<String, dynamic>?;
    if (ev == null ||
        fix == null ||
        ev['tier'] != 'exact' ||
        fix['safety'] != 'safe') continue;
    final id = ev['memberId'] as String?;
    if (id != null) byId[id] = (byId[id] ?? 0) + 1;
  }
  final entries = <Map<String, dynamic>>[];
  for (final e in byId.entries) {
    final i = index.members.indexWhere((m) => m.id == e.key);
    if (i < 0) continue;
    final m = index.members[i];
    if (!m.bodyIsExpr || !m.matchable) continue;
    final nHoles = m.holeNames.length;
    if (m.tokens.any(
      // tryParse: an unparseable hole index is treated as out of range
      // (>= nHoles), so the member is skipped rather than the run crashing.
      (t) =>
          localTokenRe.hasMatch(t) &&
          (int.tryParse(t.substring(1)) ?? nHoles) >= nHoles,
    )) continue;
    final tmpl = index.templateOf(i);
    final holes = <int, BoundHole>{};
    for (var h = 0; h < nHoles; h++) {
      if (tmpl.holeUses[h] == 0) continue; // only parameters the body uses
      final name = '\$${h + 1}';
      holes[h] = BoundHole(name, <String>[name]);
    }
    final pattern = substituteHoles(m, holes);
    if (pattern == null) continue;
    final plan = planCall(m, holes, tmpl.holeUses, conditionalUses(m));
    if (!plan.ok) continue;
    entries.add(<String, dynamic>{
      'id': 'lib.${m.category}.${m.name}',
      'util': m.qualified,
      'import': m.importUri,
      'pattern': pattern.replaceAll(RegExp(r'\s+'), ' ').trim(),
      'replacement': plan.call,
      'receiverType': m.receiverType,
      'confidence': 0.8,
      'safety': 'review',
      'matcher': 'tokens',
      'message':
          'Consider ${plan.call} instead of this copy of ${m.qualified}.',
      // A candidate rule must meet the catalog contract (every rule says why);
      // the reviewer may sharpen this generic reason before adding it.
      'why': 'Fixes and edge-case handling added to the tested ${m.qualified} '
          'reach every call site; a copy keeps its old behavior.',
      'notes':
          'derived by saropa_scan libmatch from ${e.value} proven clone(s) of lib/${m.file}; review before adding',
    });
  }
  entries.sort(
      (a, b) => jsonReq<String>(a, 'id').compareTo(jsonReq<String>(b, 'id')));
  return entries;
}
