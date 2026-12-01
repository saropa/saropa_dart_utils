/// Post-processing wrapped around `runScanAsync`: explicit file lists,
/// resolved-type verification (`--resolve`) and default-confidence hiding.
///
/// Kept out of scan.dart so the engine stays a pure "match files" step.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'catalog/catalog.dart';
import 'fix/journal.dart' show UnsafePathException, safeProjectPath;
import 'match/matcher.dart';
import 'models.dart';
import 'progress.dart' show CancelToken;
import 'resolve/type_verifier.dart';
import 'scan.dart';

/// Findings below this confidence are hidden unless `--all` / `--min-confidence`.
const double defaultDisplayConfidence = 0.5;

/// What [runPipeline] produced.
class PipelineResult {
  PipelineResult({
    required this.scan,
    required this.findings,
    required this.hidden,
    this.warnings = const <String>[],
    this.resolved = false,
  });

  /// Raw engine result (its `findings` are the pre-hiding list).
  final ScanResult scan;

  /// Findings to display / gate on.
  final List<Finding> findings;

  /// Findings hidden by the default confidence threshold.
  final List<Finding> hidden;
  final List<String> warnings;
  final bool resolved;

  /// Every finding including hidden ones (for baselines and logs).
  List<Finding> get all => <Finding>[...findings, ...hidden];
}

/// Result of [selectFiles].
class FileSelection {
  FileSelection(this.paths, this.warnings);
  final List<String> paths;
  final List<String> warnings;
}

/// Normalises an explicit file list (`--files`, `--files-from`): keeps existing
/// `.dart` files under [root], skips anything that is missing, not Dart, or
/// would be reached through a symlink / outside the project.
FileSelection selectFiles(String root, Iterable<String> raw) {
  final out = <String>{};
  final warnings = <String>[];
  for (final r in raw) {
    final path = r.trim();
    if (path.isEmpty) continue;
    final abs = p.normalize(p.isAbsolute(path) ? path : p.absolute(path));
    if (!abs.endsWith('.dart')) continue;
    if (!File(abs).existsSync()) continue; // deleted/renamed staged file
    try {
      safeProjectPath(root, abs);
    } on UnsafePathException catch (e) {
      warnings.add('skipped $path: ${e.message}');
      continue;
    }
    out.add(abs);
  }
  return FileSelection(out.toList()..sort(), warnings);
}

/// Reads a `--files-from` list ("-" = stdin), one path per line.
List<String> readFileList(String source) {
  final text = source == '-' ? _readStdin() : File(source).readAsStringSync();
  return text.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
}

String _readStdin() {
  final sb = StringBuffer();
  String? line;
  while ((line = stdin.readLineSync()) != null) {
    sb.writeln(line);
  }
  return sb.toString();
}

/// Exit code for [findings]: 1 when any is at/above [failOn], else 0.
int exitCodeFor(Iterable<Finding> findings, String failOn) {
  if (failOn == 'none') return 0;
  return findings.any((f) => failOn == 'info' || f.severity == 'warning') ? 1 : 0;
}

/// Runs the scan then applies the optional post-processing steps.
///
/// * [files] (non-null): scan only these files (see [selectFiles]); an empty
///   list scans nothing and is clean.
/// * [resolve]: verify receiver types with the analyzer using the receiver
///   range recorded by `CatalogMatcher.scanSourceDetailed`.
/// * [displayConfidence]/[showAll]: hide low-confidence findings. An explicit
///   `ScanOptions.minConfidence` is the user's choice and disables hiding.
Future<PipelineResult> runPipeline(
  ScanOptions options,
  List<CatalogEntry> catalog, {
  List<String>? files,
  bool resolve = false,
  double displayConfidence = defaultDisplayConfidence,
  bool showAll = false,
}) async {
  final warnings = <String>[];
  var opts = options;
  if (files != null) {
    final sel = selectFiles(options.root, files);
    warnings.addAll(sel.warnings);
    if (sel.paths.isEmpty) {
      return PipelineResult(
        scan: ScanResult(
          findings: const <Finding>[],
          filesScanned: 0,
          suppressedByBaseline: 0,
          errors: const <String>[],
          elapsed: Duration.zero,
        ),
        findings: const <Finding>[],
        hidden: const <Finding>[],
        warnings: warnings,
      );
    }
    opts = ScanOptions(
      root: options.root,
      paths: sel.paths,
      config: options.config,
      minConfidence: options.minConfidence,
      changedSince: options.changedSince,
      baselinePath: options.baselinePath,
      jobs: options.jobs,
      useCache: options.useCache,
      useGitignore: options.useGitignore,
      progress: options.progress,
      cancel: options.cancel,
    );
  }
  final scan = await runScanAsync(opts, catalog);
  if (scan.cancelled) {
    return PipelineResult(scan: scan, findings: scan.findings, hidden: const <Finding>[], warnings: warnings);
  }
  var found = scan.findings;
  if (resolve) {
    found = await resolveFindings(found, options.root, catalog, onWarning: warnings.add, cancel: options.cancel);
  }
  final hide = !showAll && options.minConfidence == null;
  final shown = <Finding>[];
  final hidden = <Finding>[];
  for (final f in found) {
    (hide && f.confidence < displayConfidence ? hidden : shown).add(f);
  }
  return PipelineResult(scan: scan, findings: shown, hidden: hidden, warnings: warnings, resolved: resolve);
}

/// Receiver-type verification of replaceable findings whose rule declares a
/// `receiverType`. Provable mismatches are dropped, proven matches gain 0.05
/// confidence, unresolved ones have `safe` fixes downgraded to `review`.
/// Never throws on resolution failure (a warning is reported instead).
Future<List<Finding>> resolveFindings(
  List<Finding> findings,
  String root,
  List<CatalogEntry> catalog, {
  void Function(String message)? onWarning,
  CancelToken? cancel,
  TypeVerifier? verifier,
}) async {
  final typed = <String, CatalogEntry>{
    for (final e in catalog)
      if (e.receiverType.isNotEmpty && e.isMatchable) e.id: e,
  };
  if (typed.isEmpty) return findings;
  final byFile = <String, List<int>>{};
  for (var i = 0; i < findings.length; i++) {
    final f = findings[i];
    if (f.kind == 'replaceable' && typed.containsKey(f.ruleId)) {
      byFile.putIfAbsent(f.file, () => <int>[]).add(i);
    }
  }
  if (byFile.isEmpty) return findings;

  final matcher = CatalogMatcher(catalog); // full catalog: same overlap resolution as the engine
  final v = verifier ?? TypeVerifier(root);
  final replaced = <int, Finding?>{}; // null = drop
  try {
    for (final entry in byFile.entries) {
      if (cancel?.isCancelled ?? false) break;
      final abs = p.normalize(p.join(root, entry.key));
      // Re-match the file to recover the receiver ranges (the engine only keeps findings).
      final receivers = <String, MatchedFinding>{};
      try {
        final src = File(abs).readAsStringSync();
        for (final m in matcher.scanSourceDetailed(src, entry.key)) {
          receivers[_key(m.finding)] = m;
        }
      } on Object catch (e) {
        onWarning?.call('Could not re-read ${entry.key} for --resolve: $e');
      }
      for (final i in entry.value) {
        final f = findings[i];
        final m = receivers[_key(f)];
        bool? ok;
        if (m != null && m.receiverOffset != null && m.receiverLength != null) {
          try {
            ok = await v.expressionMatches(abs, m.receiverOffset!, m.receiverLength!, typed[f.ruleId]!.receiverType);
          } on Object catch (e) {
            onWarning?.call('Type check failed for ${f.file}: $e');
          }
        }
        if (ok == false) {
          replaced[i] = null;
        } else if (ok == true) {
          replaced[i] = _copy(f, confidence: f.confidence + 0.05 > 0.99 ? 0.99 : f.confidence + 0.05);
        } else {
          final fix = f.fix;
          replaced[i] = fix == null || fix.safety != 'safe'
              ? f
              : _copy(f, fix: Fix(safety: 'review', edits: fix.edits, addImports: fix.addImports));
        }
      }
    }
  } finally {
    for (final w in v.warnings) {
      onWarning?.call(w);
    }
    if (verifier == null) await v.dispose();
  }
  return <Finding>[
    for (var i = 0; i < findings.length; i++)
      if (!replaced.containsKey(i))
        findings[i]
      else if (replaced[i] != null)
        replaced[i]!,
  ];
}

String _key(Finding f) =>
    '${f.ruleId}|${f.range.startLine}:${f.range.startCol}-${f.range.endLine}:${f.range.endCol}';

Finding _copy(Finding f, {double? confidence, Fix? fix}) => Finding(
      kind: f.kind,
      ruleId: f.ruleId,
      file: f.file,
      range: f.range,
      severity: f.severity,
      message: f.message,
      snippet: f.snippet,
      hash: f.hash,
      fix: fix ?? f.fix,
      related: f.related,
      confidence: confidence ?? f.confidence,
    );
