/// Small self-contained types for the fixer (WS-C). Findings arrive as plain
/// JSON maps per plans/scanner/ARCHITECTURE.md; these wrap just what we need.
library;

import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

/// Safety tiers in increasing order of risk.
const List<String> kSafetyTiers = <String>['safe', 'review', 'unsafe'];

/// Rank of a safety tier; unknown values rank as the riskiest (unsafe).
int safetyRank(String? safety) {
  final int i = kSafetyTiers.indexOf(safety ?? 'unsafe');
  return i < 0 ? kSafetyTiers.length - 1 : i;
}

/// A 1-based range; [endCol] is exclusive (column just after the last char).
class FixRange {
  const FixRange(this.startLine, this.startCol, this.endLine, this.endCol);

  factory FixRange.fromJson(Map<String, dynamic> j) => FixRange(
        jsonReq<int>(j, 'startLine'),
        jsonReq<int>(j, 'startCol'),
        jsonReq<int>(j, 'endLine'),
        jsonReq<int>(j, 'endCol'),
      );

  final int startLine;
  final int startCol;
  final int endLine;
  final int endCol;

  @override
  String toString() => '$startLine:$startCol-$endLine:$endCol';
}

/// One text replacement. [oldText], when supplied by the producer, must match
/// the current text of the range or the edit is considered stale.
class FixEdit {
  const FixEdit(this.file, this.range, this.newText, {this.oldText});

  factory FixEdit.fromJson(Map<String, dynamic> j) => FixEdit(
        jsonReq<String>(j, 'file'),
        FixRange.fromJson(jsonReq<Map<String, dynamic>>(j, 'range')),
        jsonReq<String>(j, 'newText'),
        oldText: jsonOpt<String>(j, 'oldText'),
      );

  final String file;
  final FixRange range;
  final String newText;
  final String? oldText;
}

/// A finding reduced to what the fixer needs.
class FixFinding {
  FixFinding({
    required this.index,
    required this.ruleId,
    required this.file,
    required this.range,
    required this.safety,
    required this.edits,
    required this.addImports,
    required this.importSymbols,
    required this.snippet,
  });

  /// Parses a Finding JSON map; returns null when it carries no fix.
  static FixFinding? tryParse(int index, Map<String, dynamic> j) {
    final Object? fix = j['fix'];
    if (fix is! Map<String, dynamic>) return null;
    final String file = (jsonOpt<String>(j, 'file')) ?? '';
    final Object? rng = j['range'];
    final FixRange range = rng is Map<String, dynamic>
        ? FixRange.fromJson(rng)
        : const FixRange(1, 1, 1, 1);
    final List<FixEdit> edits = <FixEdit>[];
    for (final Object? e
        in (jsonOpt<List<dynamic>>(fix, 'edits')) ?? <dynamic>[]) {
      if (e is! Map<String, dynamic>) continue;
      final Map<String, dynamic> m = <String, dynamic>{...e};
      m['file'] ??= file;
      edits.add(FixEdit.fromJson(m));
    }
    final Map<String, List<String>> symbols = <String, List<String>>{};
    final Object? sym = fix['importSymbols'];
    if (sym is Map) {
      sym.forEach((Object? k, Object? v) {
        if (k is String && v is List) {
          symbols[k] = v.map((Object? e) => '$e').toList();
        }
      });
    }
    return FixFinding(
      index: index,
      ruleId: (jsonOpt<String>(j, 'ruleId')) ?? '',
      file: file,
      range: range,
      safety: (jsonOpt<String>(fix, 'safety')) ?? 'unsafe',
      edits: edits,
      addImports: ((jsonOpt<List<dynamic>>(fix, 'addImports')) ?? <dynamic>[])
          .map((Object? e) => '$e')
          .toList(),
      importSymbols: symbols,
      snippet: (jsonOpt<String>(j, 'snippet')) ?? '',
    );
  }

  final int index;
  final String ruleId;
  final String file;
  final FixRange range;
  final String safety;
  final List<FixEdit> edits;
  final List<String> addImports;

  /// Optional extension to the contract: uri -> symbol names the import must
  /// expose. Needed to safely extend/reduce `show`/`hide` combinators.
  final Map<String, List<String>> importSymbols;
  final String snippet;
}

/// A finding the fixer did not apply.
class SkippedFix {
  const SkippedFix(this.ruleId, this.file, this.range, this.reason);
  final String ruleId;
  final String file;
  final String range;
  final String reason;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'ruleId': ruleId,
        'file': file,
        'range': range,
        'reason': reason,
      };
}

/// Outcome of [FixRunner.run].
class FixResult {
  FixResult({
    required this.runId,
    required this.dryRun,
    required this.appliedCount,
    required this.skipped,
    required this.changedFiles,
    required this.diff,
    required this.warnings,
    this.applied = const <Map<String, dynamic>>[],
  });

  /// The finding maps (as passed to the runner) whose fixes were applied (or
  /// would be, in a dry run), in input order.
  final List<Map<String, dynamic>> applied;

  /// Journal id (null for dry runs or when nothing changed).
  final String? runId;
  final bool dryRun;

  /// Number of findings whose fix was applied (or would be, in a dry run).
  final int appliedCount;
  final List<SkippedFix> skipped;

  /// Root-relative paths of files written (or that would be).
  final List<String> changedFiles;

  /// Unified diff of all changes.
  final String diff;
  final List<String> warnings;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'runId': runId,
        'dryRun': dryRun,
        'applied': appliedCount,
        'changedFiles': changedFiles,
        'skipped': skipped.map((SkippedFix s) => s.toJson()).toList(),
        'warnings': warnings,
      };
}
