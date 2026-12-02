/// Batch equivalence verification of the util catalog: for every entry with a
/// token template and replacement, runs ORIGINAL vs REPLACEMENT against the
/// real util package on synthesised edge-case inputs and writes
/// `verification.json` + `VERIFICATION.md`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../catalog/catalog.dart';
import '../json_access.dart'; // jsonReq: lint-clean map reads
import 'exec_sandbox.dart';
import 'extract.dart';
import 'harness.dart';
import 'imports.dart';
import 'samples.dart';
import 'signatures.dart';

/// Per-pattern verification status.
class VerifyOutcome {
  VerifyOutcome({
    required this.ruleId,
    required this.pattern,
    required this.status,
    this.samples = 0,
    this.divergedCount = 0,
    this.divergences = const <Map<String, dynamic>>[],
    this.reason,
  });

  final String ruleId;
  final String pattern;

  /// `verified`, `verified-extracted` (executed against the util file's real
  /// member text with Flutter-dependent members pruned away), `diverged`,
  /// `unverifiable` (cannot be synthesised/run in plain Dart) or `error`
  /// (harness failed unexpectedly).
  final String status;
  final int samples;
  final int divergedCount;
  final List<Map<String, dynamic>> divergences;
  final String? reason;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'pattern': pattern,
    'status': status,
    'samples': samples,
    if (divergedCount > 0) 'divergedCount': divergedCount,
    if (divergences.isNotEmpty) 'divergences': divergences,
    if (reason != null) 'reason': reason,
  };
}

/// Whole-catalog result.
class VerificationReport {
  VerificationReport(this.outcomes, this.dartVersion, this.skippedReference);

  final List<VerifyOutcome> outcomes;
  final String dartVersion;

  /// Reference-only entries (no template) that were not considered.
  final int skippedReference;

  Map<String, List<VerifyOutcome>> get byRule {
    final Map<String, List<VerifyOutcome>> m = <String, List<VerifyOutcome>>{};
    for (final VerifyOutcome o in outcomes) {
      m.putIfAbsent(o.ruleId, () => <VerifyOutcome>[]).add(o);
    }
    return m;
  }

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> rules = <String, dynamic>{};
    final List<String> ids = byRule.keys.toList()..sort();
    final Map<String, int> counts = <String, int>{};
    for (final String id in ids) {
      final List<VerifyOutcome> os = byRule[id]!;
      final String st = aggregateStatus(os);
      counts[st] = (counts[st] ?? 0) + 1;
      final List<VerifyOutcome> div = os
          .where((VerifyOutcome o) => o.status == 'diverged')
          .toList();
      rules[id] = <String, dynamic>{
        'verified': st == 'verified' || st == 'verified-extracted',
        'status': st,
        'samples': os.fold<int>(0, (int a, VerifyOutcome o) => a + o.samples),
        'divergences': <Map<String, dynamic>>[
          for (final VerifyOutcome o in div)
            for (final Map<String, dynamic> d in o.divergences)
              <String, dynamic>{'pattern': o.pattern, ...d},
        ],
        'patterns': os.map((VerifyOutcome o) => o.toJson()).toList(),
      };
    }
    return <String, dynamic>{
      'version': 1,
      'dart': dartVersion,
      'summary': <String, dynamic>{
        'rules': ids.length,
        ...counts,
        'skippedReferenceEntries': skippedReference,
      },
      'rules': rules,
    };
  }
}

/// Rule-level status from its pattern outcomes.
String aggregateStatus(List<VerifyOutcome> os) {
  if (os.any((VerifyOutcome o) => o.status == 'diverged')) return 'diverged';
  if (os.any((VerifyOutcome o) => o.status == 'error')) return 'error';
  if (os.any((VerifyOutcome o) => o.status == 'verified-extracted'))
    return 'verified-extracted';
  if (os.any((VerifyOutcome o) => o.status == 'verified')) return 'verified';
  return 'unverifiable';
}

class _Job {
  _Job(
    this.entry,
    this.synthesis,
    this.imports, {
    this.extras = const <String>[],
    this.blockedBy,
  });
  final CatalogEntry entry;
  final Synthesis synthesis;
  final List<String> imports;

  /// Imports of the util file (minus Flutter-bound ones), added so patterns
  /// that use e.g. `package:characters` compile.
  final List<String> extras;

  /// `x<N>.dart` (member-pruned copy of the util file) when extracted.
  String? localLib;
  final String? blockedBy;
  bool useExtras = true;
  VerifyOutcome? outcome;
}

class _ExtractGroup {
  _ExtractGroup(this.filePath, this.index);
  final String filePath;
  final int index;
  final List<_Job> jobs = <_Job>[];
  final Set<String> protected = <String>{};
  ExtractedLibrary? lib;
  final Map<String, String> failures = <String, String>{};
  List<_ExtractGroup>? deps;
  String get name => 'x$index.dart';
}

String _memberKey(SigMember m) =>
    m.owner.isEmpty ? m.name : '${m.owner}.${m.name}';

/// Finds the repo root (package `saropa_dart_utils`) by walking up from [from].
String? findRepoRoot(String from) {
  Directory d = Directory(p.absolute(from));
  while (true) {
    final File pub = File(p.join(d.path, 'pubspec.yaml'));
    if (pub.existsSync() && packageName(d.path) == 'saropa_dart_utils')
      return d.path;
    if (d.parent.path == d.path) return null;
    d = d.parent;
  }
}

/// Verifies every template entry of [catalog] against the util package at
/// [repoRoot]. [batchSize] entries share one `dart` process. Never throws for
/// per-entry problems; those become `unverifiable`/`error` outcomes.
Future<VerificationReport> verifyEntries(
  List<CatalogEntry> catalog, {
  required String repoRoot,
  int batchSize = 40,
  String? dartExe,
  String? timeZone = 'America/New_York',
  bool fetchPackages = false,
  Duration batchTimeout = const Duration(minutes: 5),
  void Function(String)? log,
  bool allowExec = false,
  bool trustRepoPackageConfig = false,
}) async {
  final String pkg = packageName(repoRoot);
  final String exe = dartExe ?? Platform.resolvedExecutable;
  final SigIndex sigs = SigIndex(repoRoot, pkg);
  final List<VerifyOutcome> outcomes = <VerifyOutcome>[];
  final List<_Job> jobs = <_Job>[];
  final List<_Job> blockedJobs = <_Job>[];
  sigs.filesDeclaring(
    '',
  ); // index the whole util package (also collects typedefs)
  int skipped = 0;
  final Map<String, ImportClosure> closures = <String, ImportClosure>{};
  final Map<String, PreparedLibrary?> prepared = <String, PreparedLibrary?>{};
  final Set<String> seenKeys = <String>{};

  PreparedLibrary? prep(String importUri) =>
      prepared.putIfAbsent(importUri, () {
        final String? path = sigs.pathOf(importUri);
        return path == null || !File(path).existsSync()
            ? null
            : prepareLibrary(path, repoRoot, pkg);
      });

  for (final CatalogEntry e in catalog) {
    if (e.matcher == 'reference' || e.pattern.isEmpty) {
      skipped++;
      continue;
    }
    if (!seenKeys.add('${e.id}|${e.pattern}')) continue;
    if (e.matcher != 'tokens' || e.replacement == null) {
      outcomes.add(
        VerifyOutcome(
          ruleId: e.id,
          pattern: e.pattern,
          status: 'unverifiable',
          reason: e.matcher == 'regex'
              ? 'regex matcher has no template to evaluate'
              : 'no replacement template',
        ),
      );
      continue;
    }
    final SynthesisResult sr = synthesise(e, sigs: sigs);
    if (sr.synthesis == null) {
      outcomes.add(
        VerifyOutcome(
          ruleId: e.id,
          pattern: e.pattern,
          status: 'unverifiable',
          reason: sr.unsupported,
        ),
      );
      continue;
    }
    final ImportClosure c = closures.putIfAbsent(
      e.import,
      () => scanClosure(e.import, repoRoot, pkg),
    );
    final PreparedLibrary? pl = prep(e.import);
    final List<String> extras = <String>[
      if (pl != null)
        ...pl.imports.where((String u) => u.split(' as ').first != e.import),
      'dart:typed_data',
      if (RegExp(r'\bgroupBy\(|firstWhereOrNull\(').hasMatch(e.pattern))
        'package:collection/collection.dart',
      if (RegExp(r'(?<![\w.])Random\(').hasMatch(e.pattern)) 'dart:math',
      if (e.pattern.contains('math.Random(')) 'dart:math as math',
      ..._usedUtilImports(e, sigs, closures, repoRoot, pkg),
    ];
    if (c.blockedBy != null) {
      final SigMember? t = sr.synthesis!.target;
      if (t == null || pl == null) {
        outcomes.add(
          VerifyOutcome(
            ruleId: e.id,
            pattern: e.pattern,
            status: 'unverifiable',
            reason:
                'util library needs Flutter/web (${c.blockedBy}); cannot run on the plain Dart VM${t == null ? ' (replacement member not located for extraction)' : ''}',
          ),
        );
        continue;
      }
      blockedJobs.add(
        _Job(
          e,
          sr.synthesis!,
          <String>[],
          extras: extras,
          blockedBy: c.blockedBy,
        ),
      );
      continue;
    }
    jobs.add(_Job(e, sr.synthesis!, <String>[e.import], extras: extras));
  }

  if (!allowExec) {
    // Verification runs generated code: refuse unless explicitly allowed.
    for (final _Job j in <_Job>[...jobs, ...blockedJobs]) {
      outcomes.add(
        VerifyOutcome(
          ruleId: j.entry.id,
          pattern: j.entry.pattern,
          status: 'unverifiable',
          reason: 'execution disabled (pass allowExec / --allow-exec)',
        ),
      );
    }
    return VerificationReport(outcomes, 'not run', skipped);
  }

  // Group Flutter-bound jobs by util file for member-pruned extraction; also
  // discover Flutter-bound in-package libraries they import (extracted too).
  final Map<String, _ExtractGroup> groups = <String, _ExtractGroup>{};
  _ExtractGroup groupFor(String path) =>
      groups.putIfAbsent(path, () => _ExtractGroup(path, groups.length));
  for (final _Job j in blockedJobs) {
    final _ExtractGroup g = groupFor(sigs.pathOf(j.entry.import)!);
    g.jobs.add(j);
    g.protected.add(_memberKey(j.synthesis.target!));
  }
  final List<_ExtractGroup> order = <_ExtractGroup>[];
  final Set<String> visiting = <String>{};
  void discover(_ExtractGroup g) {
    if (g.deps != null || !visiting.add(g.filePath)) return;
    g.deps = <_ExtractGroup>[];
    prepareLibrary(
      g.filePath,
      repoRoot,
      pkg,
      localFor: (String uri) {
        final String? path = sigs.pathOf(uri);
        if (path == null || !File(path).existsSync()) return null;
        final _ExtractGroup dg = groupFor(path);
        g.deps!.add(dg);
        return dg.name;
      },
    );
    for (final _ExtractGroup d in List<_ExtractGroup>.of(g.deps!)) {
      discover(d);
    }
    order.add(g);
  }

  for (final _ExtractGroup g in List<_ExtractGroup>.of(groups.values)) {
    discover(g);
  }

  // Resolve third-party packages for all jobs once.
  final Set<String> needed = <String>{
    for (final _Job j in jobs) ...closures[j.entry.import]!.packages,
    for (final _ExtractGroup g in groups.values)
      ...(prepareLibrary(g.filePath, repoRoot, pkg)?.packages ?? <String>{}),
    if (jobs.any(
          (_Job j) => j.extras.contains('package:collection/collection.dart'),
        ) ||
        blockedJobs.any(
          (_Job j) => j.extras.contains('package:collection/collection.dart'),
        ))
      'collection',
  };
  final ({Map<String, Map<String, String>> found, Set<String> missing}) pk =
      await resolvePackages(
        needed,
        repoRoot,
        fetch: fetchPackages,
        dartExe: exe,
        trustRepoPackageConfig: trustRepoPackageConfig,
      );
  final Set<String> allowedPkgs = <String>{...pk.found.keys};
  final List<_Job> runnable = <_Job>[];
  for (final _Job j in jobs) {
    final Set<String> miss = closures[j.entry.import]!.packages.intersection(
      pk.missing,
    );
    if (miss.isNotEmpty) {
      outcomes.add(
        VerifyOutcome(
          ruleId: j.entry.id,
          pattern: j.entry.pattern,
          status: 'unverifiable',
          reason: 'package(s) not resolvable: ${miss.join(', ')}',
        ),
      );
    } else {
      runnable.add(j);
    }
  }

  final String version = _dartVersion(exe);
  final Map<String, String> libSources = <String, String>{};
  if (groups.isNotEmpty) {
    await _extractAll(
      order,
      libSources,
      repoRoot,
      pkg,
      pk,
      exe,
      version,
      timeZone,
      batchTimeout,
      log,
    );
    for (final _ExtractGroup g in groups.values.where(
      (_ExtractGroup g) => g.jobs.isNotEmpty,
    )) {
      final String why =
          'util library needs Flutter/web (${g.jobs.isEmpty ? '' : g.jobs.first.blockedBy})';
      for (final _Job j in g.jobs) {
        final String key = _memberKey(j.synthesis.target!);
        final Set<String> miss = (prep(j.entry.import)?.packages ?? <String>{})
            .intersection(pk.missing);
        if (miss.isNotEmpty) {
          outcomes.add(
            VerifyOutcome(
              ruleId: j.entry.id,
              pattern: j.entry.pattern,
              status: 'unverifiable',
              reason: '$why; package(s) not resolvable: ${miss.join(', ')}',
            ),
          );
        } else if (g.lib == null || g.lib!.source == null) {
          outcomes.add(
            VerifyOutcome(
              ruleId: j.entry.id,
              pattern: j.entry.pattern,
              status: 'unverifiable',
              reason:
                  '$why; member extraction failed: ${g.lib?.failure ?? 'not attempted'}',
            ),
          );
        } else if (g.failures.containsKey(key)) {
          outcomes.add(
            VerifyOutcome(
              ruleId: j.entry.id,
              pattern: j.entry.pattern,
              status: 'unverifiable',
              reason:
                  '$why; the member itself depends on Flutter: ${g.failures[key]}',
            ),
          );
        } else {
          j.localLib = g.name;
          runnable.add(j);
        }
      }
    }
  }

  for (int i = 0; i < runnable.length; i += batchSize) {
    final List<_Job> batch = runnable.sublist(
      i,
      i + batchSize > runnable.length ? runnable.length : i + batchSize,
    );
    log?.call('verify batch ${i ~/ batchSize + 1}: ${batch.length} entries');
    await _runBatch(
      batch,
      repoRoot,
      pkg,
      pk.found,
      exe,
      timeZone,
      batchTimeout,
      version,
      allowedPkgs,
      libSources,
    );
    // Extra imports from the util file can clash with the pattern's names:
    // retry compile failures without them and keep the better result.
    final List<_Job> retry = <_Job>[
      for (final _Job j in batch)
        if (j.outcome != null &&
            j.outcome!.status == 'error' &&
            (j.outcome!.reason ?? '').startsWith('harness does not compile') &&
            j.extras.isNotEmpty)
          j,
    ];
    if (retry.isNotEmpty) {
      final Map<_Job, VerifyOutcome> first = <_Job, VerifyOutcome>{
        for (final _Job j in retry) j: j.outcome!,
      };
      for (final _Job j in retry) {
        j.useExtras = false;
        j.outcome = null;
      }
      await _runBatch(
        retry,
        repoRoot,
        pkg,
        pk.found,
        exe,
        timeZone,
        batchTimeout,
        version,
        allowedPkgs,
        libSources,
      );
      for (final _Job j in retry) {
        if (j.outcome == null || j.outcome!.status == 'error')
          j.outcome = first[j];
      }
    }
    for (final _Job j in batch) {
      outcomes.add(
        j.outcome ??
            VerifyOutcome(
              ruleId: j.entry.id,
              pattern: j.entry.pattern,
              status: 'error',
              reason: 'no result',
            ),
      );
    }
  }
  outcomes.sort((VerifyOutcome a, VerifyOutcome b) {
    final int c = a.ruleId.compareTo(b.ruleId);
    return c != 0 ? c : a.pattern.compareTo(b.pattern);
  });
  return VerificationReport(outcomes, version, skipped);
}

/// `package:` URIs of util libraries (other than the entry's own) that declare
/// helpers the PATTERN calls (e.g. `isSameDay` from a sibling extension file).
List<String> _usedUtilImports(
  CatalogEntry e,
  SigIndex sigs,
  Map<String, ImportClosure> closures,
  String repoRoot,
  String pkg,
) {
  final String? own = sigs.pathOf(e.import);
  final Set<String> names = <String>{
    for (final RegExpMatch m in RegExp(
      r'(?:\.|(?<![\w$]))([A-Za-z_]\w*)\s*(?:<[^()<>]*>)?\(',
    ).allMatches(e.pattern))
      m.group(1)!,
  };
  final Set<String> out = <String>{};
  for (final String n in names) {
    final Set<String> files = sigs.filesDeclaring(n);
    if (files.isEmpty ||
        files.length > 3 ||
        (own != null && files.contains(own)))
      continue;
    for (final String f in files) {
      final String rel = p.posix.joinAll(
        p.split(p.relative(f, from: p.join(repoRoot, 'lib'))),
      );
      final String uri = 'package:$pkg/$rel';
      final ImportClosure c = closures.putIfAbsent(
        uri,
        () => scanClosure(uri, repoRoot, pkg),
      );
      if (c.blockedBy == null && isAllowedImportUri(uri)) out.add(uri);
    }
  }
  return out.toList()..sort();
}

String _dartVersion(String exe) {
  try {
    final ProcessResult r = Process.runSync(
      exe,
      <String>['--version'],
      includeParentEnvironment: false,
      environment: scrubbedEnvironment(Directory.systemTemp.path, exe: exe),
    );
    return '${r.stdout}${r.stderr}'.trim();
  } on Object {
    return 'unknown';
  }
}

Future<void> _runBatch(
  List<_Job> batch,
  String repoRoot,
  String pkg,
  Map<String, Map<String, String>> thirdParty,
  String exe,
  String? timeZone,
  Duration timeout,
  String dartVersion,
  Set<String> allowedPkgs,
  Map<String, String> libSources,
) async {
  final Directory dir = freshTempDir('saropa_verify_');
  try {
    final RegExpMatch? vm = RegExp(r'(\d+)\.(\d+)\.\d+')
        .firstMatch(dartVersion);
    final String langVersion = vm == null
        ? '3.5'
        : '${vm.group(1)}.${vm.group(2)}';
    final Map<String, dynamic> cfg = <String, dynamic>{
      'configVersion': 2,
      'packages': <Map<String, String>>[
        <String, String>{
          'name': pkg,
          'rootUri': Uri.directory(repoRoot).toString(),
          'packageUri': 'lib/',
          'languageVersion': langVersion,
        },
        for (final MapEntry<String, Map<String, String>> e
            in thirdParty.entries)
          <String, String>{'name': e.key, ...e.value},
      ],
    };
    final File cfgFile = File(p.join(dir.path, 'package_config.json'))
      ..writeAsStringSync(jsonEncode(cfg));
    File(p.join(dir.path, 'shared.dart')).writeAsStringSync(sharedSource);
    for (int i = 0; i < batch.length; i++) {
      final _Job j = batch[i];
      File(p.join(dir.path, 'e$i.dart')).writeAsStringSync(
        generateEntrySource(
          id: j.entry.id,
          pattern: j.entry.pattern,
          imports: j.imports,
          s: j.synthesis,
          extraImports: j.useExtras ? j.extras : const <String>[],
          packages: allowedPkgs,
          localLibs: <String>[if (j.localLib != null) j.localLib!],
        ),
      );
    }
    libSources.forEach(
      (String name, String src) =>
          File(p.join(dir.path, name)).writeAsStringSync(src),
    );
    await _execute(
      batch,
      List<int>.generate(batch.length, (int i) => i),
      dir,
      cfgFile,
      exe,
      timeZone,
      timeout,
      0,
    );
  } finally {
    try {
      dir.deleteSync(recursive: true);
    } on Object {
      // temp cleanup is best effort
    }
  }
}

Future<void> _execute(
  List<_Job> batch,
  List<int> indices,
  Directory dir,
  File cfgFile,
  String exe,
  String? timeZone,
  Duration timeout,
  int depth,
) async {
  if (indices.isEmpty) return;
  final String nonce = newNonce();
  File(p.join(dir.path, 'main.dart'))
      .writeAsStringSync(generateMain(indices, nonce: nonce));
  SandboxResult r;
  try {
    r = await runSandboxed(
      exe,
      <String>['--packages=${cfgFile.path}', p.join(dir.path, 'main.dart')],
      workingDirectory: dir.path,
      extraEnv: <String, String>{if (timeZone != null) 'TZ': timeZone},
      timeout: timeout,
    );
  } on Object catch (e) {
    for (final int i in indices) {
      batch[i].outcome = VerifyOutcome(
        ruleId: batch[i].entry.id,
        pattern: batch[i].entry.pattern,
        status: 'error',
        reason: 'harness did not start: $e',
      );
    }
    return;
  }
  if (r.killed && indices.length > 1) {
    // Isolate the runaway entry.
    final int mid = indices.length ~/ 2;
    await _execute(
      batch,
      indices.sublist(0, mid),
      dir,
      cfgFile,
      exe,
      timeZone,
      timeout,
      depth + 1,
    );
    await _execute(
      batch,
      indices.sublist(mid),
      dir,
      cfgFile,
      exe,
      timeZone,
      timeout,
      depth + 1,
    );
    return;
  }
  if (r.killed) {
    final String why = r.timedOut
        ? 'timed out and was killed'
        : (r.memoryExceeded
              ? 'exceeded the memory limit and was killed'
              : 'exceeded the output limit and was killed');
    for (final int i in indices) {
      batch[i].outcome = VerifyOutcome(
        ruleId: batch[i].entry.id,
        pattern: batch[i].entry.pattern,
        status: 'error',
        reason: 'harness $why',
      );
    }
    return;
  }
  final String out = r.stdout;
  final Map<String, dynamic>? res = parseResultLine(out, nonce);
  if (res != null) {
    for (final int i in indices) {
      final Map<String, dynamic>? m = res['$i'] as Map<String, dynamic>?;
      final _Job j = batch[i];
      if (m == null || m['error'] != null) {
        j.outcome = VerifyOutcome(
          ruleId: j.entry.id,
          pattern: j.entry.pattern,
          status: 'error',
          reason: '${m?['error'] ?? 'missing result'}',
        );
        continue;
      }
      final int bad = jsonReq<int>(m, 'diverged');
      final int nondet = (m['nondeterministic'] as int?) ?? 0;
      if (jsonReq<int>(m, 'samples') == 0 && nondet > 0) {
        j.outcome = VerifyOutcome(
          ruleId: j.entry.id,
          pattern: j.entry.pattern,
          status: 'unverifiable',
          reason: 'every sample was non-deterministic (original differs from itself)',
        );
        continue;
      }
      final int? distinct = m['distinct'] as int?;
      if (bad == 0 &&
          distinct != null &&
          distinct < 2 &&
          jsonReq<int>(m, 'samples') > 0) {
        j.outcome = VerifyOutcome(
          ruleId: j.entry.id,
          pattern: j.entry.pattern,
          status: 'unverifiable',
          samples: jsonReq<int>(m, 'samples'),
          reason:
              'inconclusive: all ${m['samples']} samples produced the same result (${m['first']}), so equivalence was not exercised',
        );
        continue;
      }
      j.outcome = VerifyOutcome(
        ruleId: j.entry.id,
        pattern: j.entry.pattern,
        status: bad == 0
            ? (j.localLib != null ? 'verified-extracted' : 'verified')
            : 'diverged',
        reason: j.localLib != null
            ? 'executed against the real text of the util file with Flutter-dependent members removed'
            : null,
        samples: jsonReq<int>(m, 'samples'),
        divergedCount: bad,
        divergences: <Map<String, dynamic>>[
          for (final Map<String, dynamic> d
              in jsonReq<List<dynamic>>(m, 'divergences')
                  .cast<Map<String, dynamic>>())
            <String, dynamic>{
              ...d,
              'kind': divergenceKind('${d['original']}', '${d['replacement']}'),
            },
        ],
      );
    }
    return;
  }
  // Compile failure: attribute errors to entry files and retry the rest.
  final String err = '${r.stdout}\n${r.stderr}';
  final Set<int> culprits = <int>{
    for (final RegExpMatch m in RegExp(
      r'e(\d+)\.dart:(\d+):(\d+): Error: ([^\n]*)',
    ).allMatches(err))
      // tryParse: a bad index is dropped (not added) instead of throwing
      // and aborting the whole compile-failure attribution.
      if (int.tryParse(m.group(1) ?? '') case final int culprit) culprit,
  }..retainAll(indices.toSet());
  if (culprits.isNotEmpty) {
    for (final int i in culprits) {
      final RegExpMatch? m = RegExp('e$i\\.dart:\\d+:\\d+: Error: ([^\\n]*)')
          .firstMatch(err);
      batch[i].outcome = VerifyOutcome(
        ruleId: batch[i].entry.id,
        pattern: batch[i].entry.pattern,
        status: 'error',
        reason: 'harness does not compile: ${m?.group(1) ?? 'unknown'}',
      );
    }
    await _execute(
      batch,
      indices.where((int i) => !culprits.contains(i)).toList(),
      dir,
      cfgFile,
      exe,
      timeZone,
      timeout,
      depth + 1,
    );
    return;
  }
  if (indices.length == 1) {
    final int i = indices.single;
    final String firstErr = err
        .split('\n')
        .where((String l) => l.trim().isNotEmpty)
        .take(3)
        .join(' | ');
    batch[i].outcome = VerifyOutcome(
      ruleId: batch[i].entry.id,
      pattern: batch[i].entry.pattern,
      status: 'error',
      reason: 'harness failed: $firstErr',
    );
    return;
  }
  // Unattributable failure (e.g. inside the util package): bisect.
  final int mid = indices.length ~/ 2;
  await _execute(
    batch,
    indices.sublist(0, mid),
    dir,
    cfgFile,
    exe,
    timeZone,
    timeout,
    depth + 1,
  );
  await _execute(
    batch,
    indices.sublist(mid),
    dir,
    cfgFile,
    exe,
    timeZone,
    timeout,
    depth + 1,
  );
}

Future<void> _extractAll(
  List<_ExtractGroup> groups,
  Map<String, String> libSources,
  String repoRoot,
  String pkg,
  ({Map<String, Map<String, String>> found, Set<String> missing}) pk,
  String exe,
  String dartVersion,
  String? timeZone,
  Duration timeout,
  void Function(String)? log,
) async {
  final Directory dir = freshTempDir('saropa_extract_');
  try {
    final RegExpMatch? vm = RegExp(r'(\d+)\.(\d+)\.\d+')
        .firstMatch(dartVersion);
    final String langVersion = vm == null
        ? '3.5'
        : '${vm.group(1)}.${vm.group(2)}';
    final File cfgFile = File(p.join(dir.path, 'package_config.json'))
      ..writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'configVersion': 2,
          'packages': <Map<String, String>>[
            <String, String>{
              'name': pkg,
              'rootUri': Uri.directory(repoRoot).toString(),
              'packageUri': 'lib/',
              'languageVersion': langVersion,
            },
            for (final MapEntry<String, Map<String, String>> e
                in pk.found.entries)
              <String, String>{'name': e.key, ...e.value},
          ],
        }),
      );
    for (final _ExtractGroup g in groups) {
      log?.call('extract ${p.relative(g.filePath, from: repoRoot)}');
      final RegExp errRe = RegExp(
        'x${g.index}\\.dart:(\\d+):(\\d+): Error: ([^\\n]*)',
      );
      Future<List<CheckError>> check(String src) async {
        libSources.forEach(
          (String name, String text) =>
              File(p.join(dir.path, name)).writeAsStringSync(text),
        );
        File(p.join(dir.path, g.name)).writeAsStringSync(src);
        File(p.join(dir.path, 'x${g.index}_check.dart'))
            .writeAsStringSync("import '${g.name}';\nvoid main() {}\n");
        try {
          final SandboxResult r = await runSandboxed(
            exe,
            <String>[
              '--packages=${cfgFile.path}',
              p.join(dir.path, 'x${g.index}_check.dart'),
            ],
            workingDirectory: dir.path,
            extraEnv: <String, String>{if (timeZone != null) 'TZ': timeZone},
            timeout: timeout,
          );
          return <CheckError>[
            for (final RegExpMatch m in errRe.allMatches(
              '${r.stdout}\n${r.stderr}',
            ))
              // tryParse: skip an entry whose index/line digits overflow rather
              // than throwing (the surrounding catch would discard ALL errors).
              if (int.tryParse(m.group(1) ?? '') case final int idx)
                if (int.tryParse(m.group(2) ?? '') case final int ln)
                  CheckError(idx, ln, m.group(3)!),
          ];
        } on Object {
          return <CheckError>[];
        }
      }

      g.lib = await extractLibrary(
        filePath: g.filePath,
        repoRoot: repoRoot,
        pkg: pkg,
        protected: g.protected,
        check: check,
        protectedFailures: g.failures,
        localFor: (String uri) {
          for (final _ExtractGroup d in g.deps ?? <_ExtractGroup>[]) {
            if (d.lib?.source != null && d.name.isNotEmpty) {
              final String? path = SigIndex(repoRoot, pkg).pathOf(uri);
              if (path == d.filePath) return d.name;
            }
          }
          return null;
        },
      );
      final String? out = g.lib?.source;
      if (out != null) libSources[g.name] = out;
    }
  } finally {
    try {
      dir.deleteSync(recursive: true);
    } on Object {
      // best effort
    }
  }
}

/// Convenience: loads the catalog from [catalogDir], verifies it, and writes
/// `verification.json` and `VERIFICATION.md` into [outDir] (default
/// [catalogDir]). Returns the report.
Future<VerificationReport> verifyCatalog({
  required Directory catalogDir,
  String? repoRoot,
  Directory? outDir,
  int batchSize = 40,
  String? dartExe,
  String? timeZone = 'America/New_York',
  bool fetchPackages = false,
  void Function(String)? log,
  bool allowExec = false,
  bool trustRepoPackageConfig = false,
}) async {
  final String? root = repoRoot ?? findRepoRoot(catalogDir.path);
  if (root == null)
    throw StateError(
      'cannot locate the saropa_dart_utils package root from ${catalogDir.path}; pass repoRoot',
    );
  final List<CatalogEntry> entries = loadCatalog(catalogDir);
  final VerificationReport report = await verifyEntries(
    entries,
    repoRoot: root,
    batchSize: batchSize,
    dartExe: dartExe,
    timeZone: timeZone,
    fetchPackages: fetchPackages,
    log: log,
    allowExec: allowExec,
    trustRepoPackageConfig: trustRepoPackageConfig,
  );
  final Directory out = outDir ?? catalogDir;
  out.createSync(recursive: true);
  File(p.join(out.path, 'verification.json')).writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(report.toJson())}\n',
  );
  File(p.join(out.path, 'VERIFICATION.md'))
      .writeAsStringSync(renderMarkdown(report, entries));
  return report;
}

/// Markdown summary of [report]; [entries] adds the catalog's current safety.
String renderMarkdown(
  VerificationReport report, [
  List<CatalogEntry> entries = const <CatalogEntry>[],
]) {
  final Map<String, String> safety = <String, String>{};
  for (final CatalogEntry e in entries) {
    final String prev = safety[e.id] ?? '';
    if (prev != 'safe') safety[e.id] = e.safety;
  }
  final Map<String, List<VerifyOutcome>> by = report.byRule;
  final List<String> ids = by.keys.toList()..sort();
  final StringBuffer b = StringBuffer()
    ..writeln('# Catalog verification')
    ..writeln()
    ..writeln(
      'Generated by `verifyCatalog` (${report.dartVersion}). Each rule\'s original expression is compared with its',
    );
  b
    ..writeln(
      'replacement on synthesised edge-case inputs against the real util package.',
    )
    ..writeln()
    ..writeln(_coverageSummary(report, entries))
    ..writeln()
    ..writeln('| Rule | Declared | Result | Samples | Notes |')
    ..writeln('| --- | --- | --- | ---: | --- |');
  for (final String id in ids) {
    final List<VerifyOutcome> os = by[id]!;
    final String st = aggregateStatus(os);
    final String note = switch (st) {
      'diverged' =>
        os
            .where((VerifyOutcome o) => o.status == 'diverged')
            .map((VerifyOutcome o) {
              final Map<String, dynamic> d = o.divergences.first;
              return '`${_md(o.pattern)}`: ${o.divergedCount} divergence(s), e.g. ${_md('${d['input']}')} orig `${_md('${d['original']}')}` vs repl `${_md('${d['replacement']}')}`';
            })
            .join('<br>'),
      'verified' => '',
      _ =>
        os
            .map((VerifyOutcome o) => _md(o.reason ?? ''))
            .where((String s) => s.isNotEmpty)
            .toSet()
            .join('<br>'),
    };
    b.writeln(
      '| `$id` | ${safety[id] ?? ''} | $st | ${os.fold<int>(0, (int a, VerifyOutcome o) => a + o.samples)} | $note |',
    );
  }
  return '$b\n';
}

/// Coverage of declared-`safe` patterns by verification status, plus the load
/// policy in force (unproven `safe` is downgraded to `review` unless lenient).
String _coverageSummary(VerificationReport report, List<CatalogEntry> entries) {
  final Map<String, String> status = <String, String>{
    for (final VerifyOutcome o in report.outcomes)
      '${o.ruleId}|${o.pattern}': o.status,
  };
  final Map<String, int> counts = <String, int>{};
  final Set<String> seen = <String>{};
  for (final CatalogEntry e in entries) {
    if (e.safety != 'safe' || e.matcher == 'reference' || e.pattern.isEmpty)
      continue;
    final String k = '${e.id}|${e.pattern}';
    if (!seen.add(k)) continue;
    final String st = status[k] ?? 'absent';
    counts[st] = (counts[st] ?? 0) + 1;
  }
  final int total = seen.length;
  final int proven =
      (counts['verified'] ?? 0) + (counts['verified-extracted'] ?? 0);
  final String parts = <String>[
    for (final String k in <String>[
      'verified',
      'verified-extracted',
      'diverged',
      'error',
      'unverifiable',
      'absent',
    ])
      if ((counts[k] ?? 0) > 0) '$k ${counts[k]}',
  ].join(', ');
  return '**Declared-`safe` patterns: $total; proven $proven ($parts).** '
      'Policy: `safe` is only kept for `verified` / `verified-extracted` patterns; the other '
      '${total - proven} are downgraded to `review` at load time unless `strictVerification: false` / `--lenient-verification` is set. '
      '`verified-extracted` means the member under test ran from the real text of the util file with Flutter-dependent members removed.';
}

String _md(String s) => s.replaceAll('|', r'\|').replaceAll('\n', ' ');

/// Classifies a divergence: `original-throws` (replacement is more lenient),
/// `replacement-throws`, `num-type` (same number, int vs double) or `value`.
String divergenceKind(String original, String replacement) {
  final bool ot = original.startsWith('THROWS:');
  final bool rt = replacement.startsWith('THROWS:');
  if (ot && !rt) return 'original-throws';
  if (rt && !ot) return 'replacement-throws';
  final RegExpMatch? a = RegExp(r'^(?:int|double):(.*)$').firstMatch(original);
  final RegExpMatch? b = RegExp(r'^(?:int|double):(.*)$')
      .firstMatch(replacement);
  if (a != null &&
      b != null &&
      num.tryParse(a.group(1)!) == num.tryParse(b.group(1)!))
    return 'num-type';
  return 'value';
}

/// Extracts and schema-validates the nonce-signed result line from harness
/// [stdout]. Returns null unless exactly one line carries `@@VERIFY@@<nonce>:`
/// and its JSON has the expected shape (so forged/duplicated/garbled results
/// are never trusted).
Map<String, dynamic>? parseResultLine(String stdout, String nonce) {
  final String prefix = '$resultMarker$nonce:';
  final List<String> lines = <String>[
    for (final String l in stdout.split('\n'))
      if (l.startsWith(prefix)) l,
  ];
  if (lines.length != 1) return null;
  try {
    final Object? j = jsonDecode(lines.single.substring(prefix.length));
    if (j is! Map<String, dynamic>) return null;
    for (final MapEntry<String, dynamic> e in j.entries) {
      if (int.tryParse(e.key) == null) return null;
      final Object? v = e.value;
      if (v is! Map<String, dynamic>) return null;
      if (v.containsKey('error')) {
        if (v['error'] is! String) return null;
        continue;
      }
      final Object? samples = v['samples'];
      final Object? diverged = v['diverged'];
      final Object? divs = v['divergences'];
      if (samples is! int || diverged is! int || divs is! List<dynamic>)
        return null;
      if (samples < 0 ||
          diverged < 0 ||
          diverged > samples ||
          samples > 10000000)
        return null;
      if (divs.length > 50) return null;
      for (final Object? d in divs) {
        if (d is! Map<String, dynamic>) return null;
        if (d['original'] is! String ||
            d['replacement'] is! String ||
            d['input'] is! Map<String, dynamic>)
          return null;
      }
      // A divergence count with no evidence, or evidence with count 0, is inconsistent.
      if ((diverged == 0) != divs.isEmpty) return null;
    }
    return j;
  } on Object {
    return null;
  }
}
