/// One-call orchestration: comments -> FixRunner -> manifest -> git commit(s).
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../fix/fix_runner.dart';
import '../fix/text_utils.dart';
import 'comments.dart';
import 'git_client.dart';
import 'git_session.dart';
import 'manifest.dart';
import 'provenance_config.dart';
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

/// A group of findings applied and committed together.
class FixStep {
  FixStep(this.kind, this.key, this.findings);
  final String kind; // rule|cluster|run
  final String key; // rule id | cluster id | 'run'
  final List<Map<String, dynamic>> findings;
}

/// Session id, also the branch suffix: `20261201T101530Z`.
String newSessionId([DateTime? now]) {
  final DateTime n = (now ?? DateTime.now()).toUtc();
  String t(int v, [int w = 2]) => v.toString().padLeft(w, '0');
  return '${t(n.year, 4)}${t(n.month)}${t(n.day)}T${t(n.hour)}${t(n.minute)}${t(n.second)}Z';
}

/// Groups findings that have a fix into commit steps. Cluster key: `clusterId`
/// or, for duplicate/near-duplicate findings, `hash`; other findings group by
/// rule id.
List<FixStep> planSteps(List<Map<String, dynamic>> findings, CommitPer per) {
  final List<Map<String, dynamic>> fixable =
      findings.where((Map<String, dynamic> f) => f['fix'] is Map).toList();
  if (per == CommitPer.run) return <FixStep>[FixStep('run', 'run', fixable)];
  final Map<String, FixStep> by = <String, FixStep>{};
  for (final Map<String, dynamic> f in fixable) {
    String kind = 'rule';
    String key = '${f['ruleId'] ?? ''}';
    if (per == CommitPer.cluster) {
      final String k = '${f['kind'] ?? ''}';
      final Object? cid = f['clusterId'] ??
          ((k == 'duplicate' || k == 'near-duplicate') ? f['hash'] : null);
      if (cid != null) {
        kind = 'cluster';
        key = '$cid';
      }
    }
    (by['$kind\u0000$key'] ??= FixStep(
      kind,
      key,
      <Map<String, dynamic>>[],
    ))
        .findings
        .add(f);
  }
  return by.values.toList()
    ..sort(
      (FixStep a, FixStep b) =>
          '${a.kind}${a.key}'.compareTo('${b.kind}${b.key}'),
    );
}

/// What happened in one step.
class StepReport {
  StepReport({
    required this.step,
    required this.fix,
    this.manifestPath,
    this.manifestDigest,
    this.commit,
  });
  final FixStep step;
  final FixResult fix;
  final String? manifestPath;
  final String? manifestDigest;
  final CommitOutcome? commit;
}

class ProvenanceFixReport {
  ProvenanceFixReport(this.sessionId, this.branch, this.steps, this.warnings);
  final String sessionId;
  final String? branch;
  final List<StepReport> steps;
  final List<String> warnings;
  int get applied =>
      steps.fold(0, (int a, StepReport s) => a + s.fix.appliedCount);
}

/// Runs a fix with the provenance layer.
///
/// [rescan] (recommended with `--commit-per rule|cluster`): returns fresh
/// findings after each step, because line numbers shift when an earlier step
/// rewrote the same file. Without it, later steps rely on FixRunner's stale
/// checks and may skip findings.
Future<ProvenanceFixReport> runFixWithProvenance({
  required String root,
  required List<Map<String, dynamic>> findings,
  required ProvenanceConfig config,
  required ToolContext tool,
  String maxSafety = 'safe',
  Set<String>? rules,
  bool dryRun = false,
  int? limit,
  Future<List<Map<String, dynamic>>> Function()? rescan,
  GitClient? git,
  FixRunner? runner,
  DateTime? now,
  void Function(String message)? onWarning,
}) async {
  final String rootAbs = p.normalize(p.absolute(root));
  final FixRunner fixer = runner ?? FixRunner();
  final String session = newSessionId(now);
  final List<String> warnings = <String>[];
  void warn(String m) {
    warnings.add(m);
    onWarning?.call(m);
  }

  String? readSource(String file) {
    final File f = File(p.isAbsolute(file) ? file : p.join(rootAbs, file));
    if (!f.existsSync()) return null;
    return SourceFile.decode(f.readAsBytesSync())?.text;
  }

  List<Map<String, dynamic>> withComments(List<Map<String, dynamic>> fs) {
    final CommentAugmentation a = augmentWithProvenanceComments(
      fs,
      readSource: readSource,
      mode: config.comment,
      placement: config.placement,
    );
    return a.findings;
  }

  final bool useGit = config.git.enabled && !dryRun;
  final List<FixStep> steps = useGit
      ? planSteps(findings, config.git.commitPer)
      : <FixStep>[FixStep('run', 'run', findings)];

  if (dryRun) {
    final FixResult r = await fixer.run(
      root: rootAbs,
      findings: withComments(findings),
      maxSafety: maxSafety,
      dryRun: true,
      rules: rules,
      limit: limit,
    );
    return ProvenanceFixReport(
        session,
        null,
        <StepReport>[
          StepReport(step: steps.first, fix: r),
        ],
        warnings);
  }

  GitSession? gs;
  String? branch;
  if (useGit) {
    gs = GitSession(git ?? ProcessGitClient(rootAbs), config.git);
    final Set<String> targets = <String>{
      for (final Map<String, dynamic> f in findings)
        if (f['fix'] is Map)
          for (final Object? e
              in ((jsonReq<Map>(f, 'fix'))['edits'] as List<dynamic>? ??
                  <dynamic>[]))
            if (e is Map) '${e['file'] ?? f['file']}',
    };
    await gs.preflight(targetFiles: targets.toList());
    if (config.git.branch) branch = await gs.createBranch(session);
  }

  final List<StepReport> reports = <StepReport>[];
  int appliedSoFar = 0;
  for (int i = 0; i < steps.length; i++) {
    if (limit != null && appliedSoFar >= limit) break;
    FixStep step = steps[i];
    if (i > 0 && rescan != null) {
      final List<FixStep> fresh = planSteps(
        await rescan(),
        config.git.commitPer,
      );
      final Iterable<FixStep> same = fresh.where(
        (FixStep s) => s.kind == step.kind && s.key == step.key,
      );
      if (same.isEmpty) continue; // nothing left for this step
      step = same.first;
    } else if (i > 0) {
      warn(
        'step ${step.key}: no rescan callback, findings may be stale after earlier steps',
      );
    }
    final List<Map<String, dynamic>> input = withComments(step.findings);
    final FixResult r = await fixer.run(
      root: rootAbs,
      findings: input,
      maxSafety: maxSafety,
      dryRun: false,
      rules: rules,
      limit: limit == null ? null : limit - appliedSoFar,
    );
    appliedSoFar += r.appliedCount;
    if (r.runId == null || r.changedFiles.isEmpty) {
      reports.add(StepReport(step: step, fix: r));
      continue;
    }
    final List<Map<String, dynamic>> applied = r.applied;
    final String stepId = steps.length == 1
        ? session
        : '$session-${(i + 1).toString().padLeft(2, '0')}';

    String? mPath;
    Map<String, dynamic>? sealed;
    if (config.manifest || useGit) {
      final ({
        Map<String, List<int>> before,
        Map<String, List<int>> after
      }) bytes = readRunBytes(rootAbs, r.runId!);
      final Map<String, String> blobs = gs != null
          ? await gs.blobIds(bytes.after.keys.toList())
          : const <String, String>{};
      sealed = sealManifest(
        buildManifest(
          runId: stepId,
          sessionId: session,
          stepKey: '${step.kind}:${step.key}',
          applied: applied,
          before: bytes.before,
          after: bytes.after,
          context: tool,
          afterBlobs: blobs,
          now: now,
        ),
      );
      mPath = writeManifest(rootAbs, sealed);
    }
    CommitOutcome? co;
    if (gs != null && sealed != null) {
      final Set<String> ruleIds =
          applied.map((Map<String, dynamic> f) => '${f['ruleId']}').toSet();
      final Set<String> assur = applied.map(assuranceOf).toSet();
      final int edits = (jsonReq<List<dynamic>>(sealed, 'edits')).length;
      try {
        co = await gs.commitStep(
          StepSpec(
            stepId: stepId,
            sessionId: session,
            kind: step.kind,
            label: step.key,
            rules: ruleIds.toList()..sort(),
            assurances: assur.toList()..sort(),
            files: r.changedFiles,
            manifest: sealed,
            manifestRelPath: mPath,
            editCount: edits,
          ),
          catalogHash: tool.catalogHash,
        );
      } on GitProvenanceError catch (e) {
        throw GitProvenanceError(
          e.code,
          '${e.message}\n  (files were rewritten by fix run ${r.runId}; undo: saropa_scan fix --undo --run-id ${r.runId})',
          hint: e.hint,
        );
      }
      co.warnings.forEach(warn);
    }
    reports.add(
      StepReport(
        step: step,
        fix: r,
        manifestPath: mPath,
        manifestDigest: sealed?['digest'] as String?,
        commit: co,
      ),
    );
  }
  return ProvenanceFixReport(session, branch, reports, warnings);
}
