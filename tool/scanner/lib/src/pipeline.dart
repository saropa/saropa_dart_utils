/// Post-processing wrapped around `runScanAsync`: explicit file lists,
/// resolved-type verification (`--resolve`) and default-confidence hiding.
///
/// Kept out of scan.dart so the engine stays a pure "match files" step.
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart' show parseString;
import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;

import 'catalog/catalog.dart';
import 'catalog/util_version.dart';
import 'libmatch/libmatch.dart';
import 'report/report.dart' show libmatchSummary;
import 'fix/journal.dart' show UnsafePathException, safeProjectPath;
import 'match/matcher.dart';
import 'match/suppress.dart';
import 'normalize/normalize.dart' show NormalizeOptions, normalizeSource;
import 'json_access.dart';
import 'models.dart';
import 'progress.dart' show CancelToken;
import 'resolve/lib_resolve.dart';
import 'resolve/type_verifier.dart';
import 'scan.dart';

/// Findings below this confidence are hidden unless `--all` / `--min-confidence`.
const double defaultDisplayConfidence = 0.5;

/// Confidence given to a `needsResolve` finding whose receiver type could not be proven.
const double _unprovenConfidence = 0.45;

/// What [runPipeline] produced.
class PipelineResult {
  PipelineResult({
    required this.scan,
    required this.findings,
    required this.hidden,
    this.warnings = const <String>[],
    this.resolved = false,
    this.libMatch,
    this.projectUtil = const ProjectUtilInfo(null, 'none'),
    this.resolveStats,
    this.hiddenTypeAmbiguous = 0,
  });

  /// Outcome of receiver-type verification (null when it did not run).
  final ResolveStats? resolveStats;

  /// Hidden findings of type-ambiguous (`needsResolve`) rules: the receiver type could not be proven.
  final int hiddenTypeAmbiguous;

  /// Outcome of the library-match stage (null when it was turned off).
  final LibMatchSummary? libMatch;

  /// The saropa_dart_utils version the scanned project uses.
  final ProjectUtilInfo projectUtil;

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
  return text
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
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
  return findings.any((f) => failOn == 'info' || f.severity == 'warning')
      ? 1
      : 0;
}

/// What the library-match stage did (reported in the footer and JSON).
class LibMatchSummary {
  LibMatchSummary({
    this.ran = false,
    this.indexOrigin = '',
    this.indexNote = '',
    this.indexUtilVersion,
    this.members = 0,
    this.found = 0,
    this.corroborated = 0,
    this.suppressed = 0,
    this.flutterSuppressed = 0,
    this.exact = 0,
    this.near = 0,
    this.hiddenNear = 0,
    this.ownDefinitionsSkipped = 0,
    this.error,
  });

  /// Shown findings by tier (`exact` = exact/literal copies) and near copies held back by the
  /// default similarity gate / dropped as the util's own definition.
  final int exact;
  final int near;
  final int hiddenNear;
  final int ownDefinitionsSkipped;

  /// `summary.libmatch` (JSON): `dropped` = hidden near matches + own definitions skipped.
  Map<String, dynamic> toSummaryJson() => libmatchSummary(
        exact: exact,
        near: near,
        dropped: hiddenNear + ownDefinitionsSkipped,
      );

  final bool ran;
  final String indexOrigin;

  /// Non-empty when the index was not the prebuilt asset (built on the fly / embedded).
  final String indexNote;
  final String? indexUtilVersion;
  final int members;
  final int found;
  final int corroborated;
  final int suppressed;
  final int flutterSuppressed;

  /// Why the stage could not run (reported, never silent).
  final String? error;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'ran': ran,
        'index': indexOrigin,
        if (indexNote.isNotEmpty) 'indexNote': indexNote,
        'indexUtilVersion': indexUtilVersion,
        'members': members,
        'found': found,
        'corroboratedCatalogFindings': corroborated,
        'suppressedByCatalog': suppressed,
        'exact': exact,
        'near': near,
        'hiddenNear': hiddenNear,
        'ownDefinitionsSkipped': ownDefinitionsSkipped,
        if (error != null) 'error': error,
      };

  /// One footer clause.
  String get footer {
    if (error != null) return 'library match NOT run: $error';
    final src = indexNote.isEmpty ? '' : ' ($indexNote)';
    return 'library match: $found finding(s), ${corroborated + suppressed} agreed with catalog rules, '
        '$members util members$src'
        '${hiddenNear > 0 ? '; $hiddenNear near matches hidden: use `saropa_scan libmatch --preset loose`' : ''}';
  }
}

/// Qualified-name / bare-name lookup of `since` over the index.
class _SinceLookup {
  _SinceLookup(UtilIndex? index) {
    if (index == null) return;
    final byName = <String, Set<String?>>{};
    for (final m in index.members) {
      byQualified[m.qualified] = m.since;
      byId[m.id] = m.since;
      (byName[m.name] ??= <String?>{}).add(m.since);
    }
    for (final e in byName.entries) {
      if (e.value.length == 1) byBare[e.key] = e.value.first;
    }
  }
  final Map<String, String?> byQualified = <String, String?>{};
  final Map<String, String?> byId = <String, String?>{};
  final Map<String, String?> byBare = <String, String?>{};

  String? sinceOf(String util) => byQualified[util] ?? byBare[util];
}

/// Adds the additive version fields to a utils finding: `utilSince`,
/// `needsUpgrade` (`{minVersion: x.y.z}` when the project's util is older) / `notInstalled`
/// (the project does not depend on the package), `fix.requiresUpgrade`.
Finding annotateUtilVersion(
  Finding f, {
  required String? since,
  required ProjectUtilInfo project,
}) {
  final extra = <String, dynamic>{...f.extra};
  if (since != null) extra['utilSince'] = since;
  var fix = f.fix;
  String? need;
  if (project.source == 'none') {
    extra['notInstalled'] = true;
  } else if (since != null) {
    final c = compareVersions(project.version, since);
    if (c != null && c < 0) need = since;
  }
  if (need != null) {
    extra['needsUpgrade'] = <String, dynamic>{'minVersion': need};
    if (fix != null) {
      fix = Fix(
        safety: fix.safety,
        edits: fix.edits,
        addImports: fix.addImports,
        extra: <String, dynamic>{...fix.extra, 'requiresUpgrade': true},
      );
    }
  }
  // Imports a catalog / index entry asks us to insert must name this package only.
  if (fix != null &&
      fix.addImports.any((i) => !i.startsWith('package:saropa_dart_utils/'))) {
    fix = Fix(
      safety: fix.safety,
      edits: fix.edits,
      addImports: <String>[
        for (final i in fix.addImports)
          if (i.startsWith('package:saropa_dart_utils/')) i,
      ],
      extra: fix.extra,
    );
  }
  return f.copyWith(fix: fix, extra: extra);
}

/// Runs libmatch next to the catalog scan and merges: catalog findings win,
/// agreeing libmatch findings corroborate them. Returns the combined list.
Future<(List<Finding>, LibMatchSummary)> runLibMatchStage({
  required ScanOptions options,
  required List<Finding> catalogFindings,
  required List<CatalogEntry> catalog,
  required ProjectUtilInfo project,
  List<String> paths = const <String>[],
  void Function(String)? onWarning,
  bool verifyTypes = true,
}) async {
  final root = options.root;
  final load = await loadLibIndex(
    projectRoot: root,
    useCache: options.useCache,
  );
  final index = load.index;
  if (index == null) {
    final msg = load.message;
    onWarning?.call('library match skipped: $msg');
    return (
      _annotate(catalogFindings, catalog, null, project),
      LibMatchSummary(error: msg),
    );
  }
  final run = await LibMatchRunner(
    root: root,
    index: index,
    options: LibMatchOptions.preset(LibMatchPreset.balanced),
    config: options.config,
    progress: options.progress,
    cancel: options.cancel,
    useCache: options.useCache,
    useGitignore: options.useGitignore,
  ).run(paths: paths);
  final cfg = options.config;
  // A libmatch finding is the same advice as the catalog rules of its util, so
  // ignoring/turning off any of those rules (config or inline directive) also
  // silences it, besides its own `lib.*` id.
  final catalogIdsByUtil = <String, List<String>>{};
  for (final e in catalog) {
    (catalogIdsByUtil[e.util] ??= <String>[]).add(e.id);
  }
  final suppressionsByFile = <String, Suppressions>{};
  Suppressions suppressionsOf(String rel) =>
      suppressionsByFile.putIfAbsent(rel, () {
        try {
          final src = File(p.join(root, rel)).readAsStringSync();
          // Prefer real comment tokens so a `// ignore:` inside a string
          // literal is not a directive (same as the matcher); fall back to
          // the line-based parser only when the source cannot be tokenized.
          try {
            final unit = normalizeSource(
              src,
              options: const NormalizeOptions(renameLocals: false),
            );
            return Suppressions.fromComments(
              src,
              unit.commentRanges,
              (o) => unit.lineInfo.getLocation(o).lineNumber,
            );
          } on Object {
            return Suppressions.parse(src);
          }
        } on Object {
          return Suppressions.parse('');
        }
      });
  bool libSilenced(Map<String, dynamic> f) {
    final ev = jsonOpt<Map<dynamic, dynamic>>(f, 'libmatch');
    final util = ev == null ? '' : '${jsonOpt<Object>(ev, 'util')}';
    final ids = <String>[
      '${jsonOpt<Object>(f, 'ruleId')}',
      ...?catalogIdsByUtil[util]
    ];
    final rng = jsonOpt<Map<dynamic, dynamic>>(f, 'range');
    final line = (rng == null ? null : jsonOpt<int>(rng, 'startLine')) ?? 0;
    final sup = suppressionsOf('${jsonOpt<Object>(f, 'file')}');
    return ids.any(
      (id) =>
          cfg.ignoreRules.contains(id) ||
          cfg.severities[id] == 'off' ||
          sup.isSuppressed(id, line),
    );
  }

  var lib = <Map<String, dynamic>>[
    for (final f in run.findings)
      if (!libSilenced(f) &&
          ((jsonOpt<num>(f, 'confidence')) ?? 0) >= cfg.minConfidence)
        f,
  ];
  // Same receiver-type verification the catalog findings get: a util whose receiver
  // type is known is dropped when the matched receiver is provably another type.
  if (verifyTypes)
    lib = await verifyLibFindings(lib, root, index, onWarning: onWarning);
  final cat = <Map<String, dynamic>>[
    for (final f in catalogFindings) f.toJson(),
  ];
  final m = mergeWithCatalog(cat, lib);
  final merged = <Finding>[
    for (final f in m.catalogFindings) Finding.fromJson(f),
    for (final f in m.libFindings) Finding.fromJson(f),
  ];
  final origin = index.origin;
  final note = origin.startsWith('prebuilt:')
      ? ''
      : origin == 'embedded'
          ? 'util index built into the executable'
          : 'util index built on the fly from the installed package ($origin)';
  final summary = LibMatchSummary(
    ran: true,
    indexOrigin: origin,
    indexNote: note,
    indexUtilVersion: index.data.utilVersion,
    members: index.members.length,
    found: m.libFindings.length,
    corroborated: m.corroborated,
    suppressed: m.suppressed,
    flutterSuppressed: run.flutterSuppressed,
    exact: m.libFindings.where((f) => _libTier(f) != 'near').length,
    near: m.libFindings.where((f) => _libTier(f) == 'near').length,
    hiddenNear: run.hiddenNear.length,
    ownDefinitionsSkipped: run.selfSkipped,
  );
  return (_annotate(merged, catalog, index, project), summary);
}

List<Finding> _annotate(
  List<Finding> findings,
  List<CatalogEntry> catalog,
  UtilIndex? index,
  ProjectUtilInfo project,
) {
  final since = _SinceLookup(index);
  final utilOf = <String, String>{for (final e in catalog) e.id: e.util};
  return <Finding>[
    for (final f in findings)
      if (f.kind != 'replaceable')
        f
      else
        () {
          final ev = jsonOpt<Map<String, dynamic>>(f.extra, 'libmatch');
          String util;
          String? s;
          if (ev != null) {
            util = '${jsonOpt<Object>(ev, 'util')}';
            s = since.byId['${jsonOpt<Object>(ev, 'memberId')}'] ??
                since.sinceOf(util);
          } else {
            util = utilOf[f.ruleId] ?? f.ruleId;
            s = since.sinceOf(util);
          }
          return annotateUtilVersion(
            f.copyWith(extra: <String, dynamic>{...f.extra, 'util': util}),
            since: s,
            project: project,
          );
        }(),
  ];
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
  bool libMatch = true,
  bool autoResolve = true,
}) async {
  final projectUtil = detectProjectUtilVersion(options.root);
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
    opts = options.copyWith(paths: sel.paths);
  }
  final scan = await runScanAsync(opts, catalog);
  if (scan.cancelled) {
    return PipelineResult(
      scan: scan,
      findings: scan.findings,
      hidden: const <Finding>[],
      warnings: warnings,
    );
  }
  var found = scan.findings;
  if (libMatch && opts.baselinePath != null) {
    // Merge against the catalog findings the baseline has not hidden yet, so a
    // baselined catalog finding does not resurface as its libmatch twin; the
    // baseline is applied to the merged list below.
    final full = await runScanAsync(
      opts.copyWith(clearBaseline: true, quiet: true),
      catalog,
    );
    found = full.findings;
  }
  final rstats = ResolveStats();
  if (resolve) {
    found = await resolveFindings(
      found,
      options.root,
      catalog,
      onWarning: warnings.add,
      cancel: options.cancel,
      stats: rstats,
    );
  } else if (autoResolve) {
    // Default: ambiguous rules (list./iterable./map./string.) are verified lazily, only for files with candidates.
    found = await resolveFindings(
      found,
      options.root,
      catalog,
      onWarning: warnings.add,
      cancel: options.cancel,
      ambiguousOnly: true,
      stats: rstats,
    );
  }
  LibMatchSummary? libSummary;
  if (libMatch) {
    // --changed-since: libmatch discovers files itself, so restrict it to the
    // same changed set the catalog scan used.
    var libPaths = opts.paths;
    Set<String>? changed;
    if (opts.changedSince != null && libPaths.isEmpty) {
      changed = gitChangedFiles(opts.root, opts.changedSince!, <String>[]);
      if (changed != null && changed.isNotEmpty) {
        libPaths = <String>[for (final c in changed) p.join(opts.root, c)]
            .where((f) => f.endsWith('.dart'))
            .toList();
      }
    }
    var (merged, summary) = await runLibMatchStage(
      options: opts,
      catalogFindings: found,
      catalog: catalog,
      project: projectUtil,
      paths: libPaths,
      onWarning: warnings.add,
    );
    if (changed != null)
      merged = <Finding>[
        for (final f in merged)
          if (changed.contains(f.file)) f,
      ];
    final base = options.baselinePath == null
        ? const <String>{}
        : loadBaseline(options.baselinePath!);
    final keys = occurrenceFingerprints(merged);
    found = <Finding>[
      for (var i = 0; i < merged.length; i++)
        if ((options.minConfidence == null ||
                merged[i].confidence >= options.minConfidence!) &&
            !base.contains(keys[i]))
          merged[i],
    ];
    libSummary = summary;
  } else {
    found = _annotate(found, catalog, null, projectUtil);
  }
  found = dropSelfDefinitions(found, options.root, catalog, projectUtil);
  final ambiguousIds = <String>{
    for (final e in catalog)
      if (e.isTypeAmbiguous) e.id,
  };
  final hide = !showAll && options.minConfidence == null;
  final shown = <Finding>[];
  final hidden = <Finding>[];
  for (final f in found) {
    (hide && f.confidence < displayConfidence ? hidden : shown).add(f);
  }
  return PipelineResult(
    scan: scan,
    findings: shown,
    hidden: hidden,
    warnings: warnings,
    resolved: resolve,
    libMatch: libSummary,
    projectUtil: projectUtil,
    resolveStats: rstats,
    hiddenTypeAmbiguous:
        hidden.where((f) => ambiguousIds.contains(f.ruleId)).length,
  );
}

/// Counters of one [resolveFindings] run (for the footer).
class ResolveStats {
  int confirmed = 0;
  int dropped = 0;
  int unresolved = 0;

  /// Findings recovered from a lower-ranked overlapping rule after the winner failed the type check.
  int retried = 0;
}

bool _overlaps(Range a, Range b) {
  bool before(int l1, int c1, int l2, int c2) =>
      l1 < l2 || (l1 == l2 && c1 <= c2);
  return before(a.startLine, a.startCol, b.endLine, b.endCol) &&
      before(b.startLine, b.startCol, a.endLine, a.endCol) &&
      !(a.endLine == b.startLine && a.endCol == b.startCol) &&
      !(b.endLine == a.startLine && b.endCol == a.startCol);
}

/// Drops findings that flag the util library's own code: everything under `lib/` when the
/// scanned package IS saropa_dart_utils, and any finding inside an extension member that is
/// the very util the rule suggests (`String nullIfEmpty()` defined as `isEmpty ? null : this`).
List<Finding> dropSelfDefinitions(
  List<Finding> findings,
  String root,
  List<CatalogEntry> catalog,
  ProjectUtilInfo project,
) {
  if (findings.isEmpty) return findings;
  final self = project.source == 'self';
  final utilOf = <String, String>{for (final e in catalog) e.id: e.util};
  final byFile = <String, List<Finding>>{};
  for (final f in findings) {
    (byFile[f.file] ??= <Finding>[]).add(f);
  }
  final drop = <Finding>{};
  for (final entry in byFile.entries) {
    if (self && entry.key.startsWith('lib/')) {
      drop.addAll(entry.value);
      continue;
    }
    // Only files that contain an extension declaration can define a util.
    String? src;
    try {
      src = File(p.join(root, entry.key)).readAsStringSync();
    } on Object {
      continue;
    }
    if (!src.contains('extension')) continue;
    CompilationUnit? unit;
    try {
      unit = parseString(content: src, throwIfDiagnostics: false).unit;
    } on Object {
      continue;
    }
    final lineStarts = <int>[0];
    for (var i = 0; i < src.length; i++) {
      if (src.codeUnitAt(i) == 10) lineStarts.add(i + 1);
    }
    for (final f in entry.value) {
      final name = (utilOf[f.ruleId] ?? f.ruleId.split('.').last).replaceAll(
        RegExp(r'[^\w].*$'),
        '',
      );
      final ruleName = f.ruleId.split('.').last;
      if (f.range.startLine < 1 || f.range.startLine > lineStarts.length)
        continue;
      final off = lineStarts[f.range.startLine - 1] + f.range.startCol - 1;
      for (final d in unit.declarations) {
        if (d is! ExtensionDeclaration) continue;
        for (final m in d.members) {
          if (m is MethodDeclaration &&
              off >= m.offset &&
              off < m.end &&
              (m.name.lexeme == ruleName ||
                  (name.isNotEmpty && m.name.lexeme == name))) {
            drop.add(f);
          }
        }
      }
    }
  }
  return drop.isEmpty
      ? findings
      : <Finding>[
          for (final f in findings)
            if (!drop.contains(f)) f,
        ];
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
  bool ambiguousOnly = false,
  ResolveStats? stats,
}) async {
  // Several patterns share a rule id: an ambiguous (needsResolve) pattern must not be
  // hidden by a later, non-ambiguous entry of the same id.
  final typed = <String, CatalogEntry>{};
  for (final e in catalog) {
    if (e.receiverType.isEmpty ||
        !e.isMatchable ||
        (ambiguousOnly && !e.isTypeAmbiguous)) continue;
    final prev = typed[e.id];
    if (prev == null || (!prev.isTypeAmbiguous && e.isTypeAmbiguous))
      typed[e.id] = e;
  }
  if (typed.isEmpty) return findings;
  final byFile = <String, List<int>>{};
  for (var i = 0; i < findings.length; i++) {
    final f = findings[i];
    if (f.kind == 'replaceable' && typed.containsKey(f.ruleId)) {
      byFile.putIfAbsent(f.file, () => <int>[]).add(i);
    }
  }
  if (byFile.isEmpty) return findings;

  final matcher = CatalogMatcher(
    catalog,
  ); // full catalog: same overlap resolution as the engine
  final v = verifier ?? TypeVerifier(root);
  final replaced = <int, Finding?>{}; // null = drop
  final extra = <Finding>[]; // findings recovered from overlap alternates
  final entryById = <String, CatalogEntry>{for (final e in catalog) e.id: e};
  double confirmedConfidence(Finding f) {
    final rc = entryById[f.ruleId]?.resolvedConfidence;
    if (rc != null) return rc;
    return f.confidence + 0.05 > 0.99 ? 0.99 : f.confidence + 0.05;
  }

  try {
    for (final entry in byFile.entries) {
      if (cancel?.isCancelled ?? false) break;
      final abs = p.normalize(p.join(root, entry.key));
      // Re-match the file to recover the receiver ranges (the engine only keeps findings).
      final receivers = <String, MatchedFinding>{};
      var alternates = const <MatchedFinding>[];
      try {
        final src = File(abs).readAsStringSync();
        final outcome = matcher.scanChecked(src, entry.key);
        for (final m in outcome.findings) {
          receivers[_key(m.finding)] = m;
        }
        alternates = outcome.alternates;
      } on Object catch (e) {
        onWarning?.call('Could not re-read ${entry.key} for --resolve: $e');
      }
      for (final i in entry.value) {
        final f = findings[i];
        final m = receivers[_key(f)];
        bool? ok;
        if (m != null && m.receiverOffset != null && m.receiverLength != null) {
          try {
            ok = await v.expressionMatches(
              abs,
              m.receiverOffset!,
              m.receiverLength!,
              typed[f.ruleId]!.receiverType,
            );
          } on Object catch (e) {
            onWarning?.call('Type check failed for ${f.file}: $e');
          }
        }
        if (ok == false) {
          // The winner of an overlap was the wrong type (String rule over a List rule):
          // retry the rules it had beaten before giving the finding up.
          Finding? recovered;
          for (final alt in alternates) {
            if (alt.finding.ruleId == f.ruleId ||
                !_overlaps(alt.finding.range, f.range)) continue;
            final ae = alt.entry;
            if (ae.receiverType.isEmpty ||
                alt.receiverOffset == null ||
                alt.receiverLength == null) continue;
            if (findings.any(
              (o) =>
                  !identical(o, f) &&
                  o.file == f.file &&
                  _overlaps(o.range, alt.finding.range),
            )) continue;
            bool? aok;
            try {
              aok = await v.expressionMatches(
                abs,
                alt.receiverOffset!,
                alt.receiverLength!,
                ae.receiverType,
              );
            } on Object {
              aok = null;
            }
            if (aok == true) {
              recovered = alt.finding;
              break;
            }
          }
          replaced[i] = null;
          if (recovered != null) {
            extra.add(
              _copy(recovered, confidence: confirmedConfidence(recovered)),
            );
            stats?.retried++;
            stats?.confirmed++;
          } else {
            stats?.dropped++;
          }
        } else if (ok == true) {
          replaced[i] = _copy(f, confidence: confirmedConfidence(f));
          stats?.confirmed++;
        } else {
          final fix = f.fix;
          stats?.unresolved++;
          // Unproven receiver type: never `safe`. Rules that already ship below the display tier
          // (`needsResolve`) keep their low confidence; other ambiguous rules are lowered.
          final lowered =
              f.confidence - 0.15 < 0.05 ? 0.05 : f.confidence - 0.15;
          // A `needsResolve` rule whose receiver stays unproven is never above the display tier,
          // whatever confidence the rule ships with (it is only a candidate until proven).
          final needs = typed[f.ruleId]?.needsResolve ?? false;
          final capped = needs && f.confidence >= defaultDisplayConfidence
              ? _unprovenConfidence
              : null;
          replaced[i] = _copy(
            f,
            confidence: needs ? capped : (ambiguousOnly ? lowered : null),
            fix: fix == null || fix.safety != 'safe'
                ? null
                : Fix(
                    safety: 'review',
                    edits: fix.edits,
                    addImports: fix.addImports,
                    extra: fix.extra,
                  ),
          );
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
    ...extra,
  ];
}

String _key(Finding f) =>
    '${f.ruleId}|${f.range.startLine}:${f.range.startCol}-${f.range.endLine}:${f.range.endCol}';

Finding _copy(Finding f, {double? confidence, Fix? fix}) =>
    f.copyWith(confidence: confidence, fix: fix);

/// `libmatch.tier` of a finding map, or null when absent / not a map.
String? _libTier(Map<String, dynamic> f) {
  final lm = jsonOpt<Map<dynamic, dynamic>>(f, 'libmatch');
  return lm == null ? null : jsonOpt<String>(lm, 'tier');
}
