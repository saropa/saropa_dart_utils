/// 1-for-1 assurance ladder (doc 04): grades a proposed replacement
/// PROVEN / VERIFIED / TESTED / REVIEW / UNSAFE with explicit evidence.
///
/// A label is the MIN over the layers that ran; a layer that could not run
/// caps the label and never raises it.
library;

import 'dart:async';
import 'dart:io' show stderr;

import 'assure_types.dart';
import 'ast_util.dart';
import 'differential.dart';
import 'effects.dart';
import 'inline.dart';
import 'project_tests.dart';
import 'typecheck.dart';

export 'assure_types.dart';
export 'param_opt.dart';

/// Minimum differential cases for a TESTED pass.
const int kMinDifferentialCases = 12;

/// Pure combination rule (tested directly): layer caps never raise, hazards cap.
AssuranceLabel combine({
  required LayerResult l1,
  required LayerResult l2,
  required List<Hazard> hazards,
  LayerResult? l4,
  LayerResult? l5,
}) {
  if (l4 != null && l4.status == LayerStatus.failed)
    return AssuranceLabel.unsafe;
  if (l5 != null && l5.status == LayerStatus.failed)
    return AssuranceLabel.unsafe;
  var base = AssuranceLabel.min(
    l2.cap,
    l1.cap == AssuranceLabel.unsafe
        ? AssuranceLabel.unsafe
        : AssuranceLabel.proven,
  );
  for (final Hazard h in hazards) {
    base = AssuranceLabel.min(base, h.severity.cap);
  }
  AssuranceLabel label;
  if (l1.cap.index >= AssuranceLabel.verified.index &&
      l1.status == LayerStatus.passed) {
    label = AssuranceLabel.min(base, l1.cap);
  } else {
    final bool dynPass = l4 != null && l4.status == LayerStatus.passed;
    final bool testPass = l5 != null && l5.status == LayerStatus.passed;
    label = AssuranceLabel.min(
      base,
      (dynPass || testPass) ? AssuranceLabel.tested : AssuranceLabel.review,
    );
  }
  // PROVEN needs a hazard-free region (notes included) and L2 actually run.
  if (label == AssuranceLabel.proven && (hazards.isNotEmpty || !l2.ran))
    label = AssuranceLabel.verified;
  if (!l2.ran) label = AssuranceLabel.min(label, AssuranceLabel.review);
  return label;
}

/// Grades one occurrence/replacement pair.
Future<Assurance> assess(AssureRequest req) async {
  final List<LayerResult> layers = <LayerResult>[];
  final List<Hazard> hazards = <Hazard>[];

  // Structural pre-checks (part files, mirrors, generated code).
  if (req.filePath != null &&
      (req.filePath!.endsWith('.g.dart') ||
          req.filePath!.endsWith('.freezed.dart'))) {
    hazards.add(
      const Hazard(
        'generated-code',
        HazardSeverity.hard,
        'generated file: never edit',
      ),
    );
  }
  if (RegExp(r'^\s*part\s+of\b', multiLine: true).hasMatch(req.source)) {
    hazards.add(
      const Hazard(
        'part-file',
        HazardSeverity.review,
        'part file: private-member access and imports resolve through the library',
      ),
    );
  }
  if (req.source.contains('dart:mirrors')) {
    hazards.add(
      const Hazard(
        'mirrors',
        HazardSeverity.review,
        'dart:mirrors in use: reflection by name may observe the change',
      ),
    );
  }

  // L2 first: it yields the resolved unit L3 uses.
  final TypeCheck tc = await runTypeCheck(req);
  hazards.addAll(tc.hazards);

  // L3.
  final List<Hazard> eff = analyzeEffects(req, resolved: tc.pristine);
  hazards.addAll(eff);

  // L1.
  LayerResult l1;
  List<String> notes = const <String>[];
  if (req.utilSource == null) {
    l1 = const LayerResult(
      layer: 'L1',
      status: LayerStatus.skipped,
      cap: AssuranceLabel.review,
      reason: 'no util source supplied',
    );
  } else {
    final UtilSig? util = parseUtil(req.utilSource!);
    if (util == null) {
      l1 = const LayerResult(
        layer: 'L1',
        status: LayerStatus.inconclusive,
        cap: AssuranceLabel.review,
        reason: 'util source does not parse as a function/member',
      );
    } else {
      final RoundTrip rt = roundTrip(req, util);
      l1 = rt.result;
      hazards.addAll(rt.hazards);
      notes = parameterNotes(req, util);
    }
  }
  layers.add(l1);
  layers.add(tc.result);
  final AssuranceLabel l3cap = eff.fold(
    AssuranceLabel.proven,
    (AssuranceLabel a, Hazard h) => AssuranceLabel.min(a, h.severity.cap),
  );
  layers.add(
    LayerResult(
      layer: 'L3',
      status: eff.isEmpty
          ? LayerStatus.passed
          : (l3cap == AssuranceLabel.unsafe
                ? LayerStatus.failed
                : LayerStatus.inconclusive),
      cap: l3cap,
      reason: eff.isEmpty ? 'no hazards' : '${eff.length} hazard(s)',
      details: eff.map((Hazard h) => '${h.severity.name}: ${h.id}').toList(),
    ),
  );

  // L4 (opt-in, never without allowExec).
  LayerResult l4;
  if (!req.allowExec) {
    l4 = const LayerResult(
      layer: 'L4',
      status: LayerStatus.skipped,
      cap: AssuranceLabel.review,
      reason: 'execution not allowed (--allow-exec)',
    );
  } else {
    try {
      final DifferentialOutcome o =
          await (req.differentialRunner ?? defaultDifferentialRunner)(req)
              .timeout(req.layerTimeout);
      if (o.mismatches > 0) {
        l4 = LayerResult(
          layer: 'L4',
          status: LayerStatus.failed,
          cap: AssuranceLabel.unsafe,
          reason: '${o.mismatches}/${o.cases} case(s) differ',
          details: <String>[if (o.counterexample != null) o.counterexample!],
        );
        hazards.add(
          Hazard(
            'differential-mismatch',
            HazardSeverity.hard,
            o.counterexample ?? 'behaviour differs',
            layer: 'L4',
          ),
        );
      } else if (o.cases >= kMinDifferentialCases) {
        l4 = LayerResult(
          layer: 'L4',
          status: LayerStatus.passed,
          cap: AssuranceLabel.tested,
          reason: '${o.cases} cases agree',
        );
      } else {
        l4 = LayerResult(
          layer: 'L4',
          status: LayerStatus.inconclusive,
          cap: AssuranceLabel.review,
          reason:
              o.note ??
              'only ${o.cases} case(s) ran (need $kMinDifferentialCases)',
        );
      }
    } on Object catch (e) {
      l4 = LayerResult(
        layer: 'L4',
        status: LayerStatus.skipped,
        cap: AssuranceLabel.review,
        reason: 'differential run failed: $e',
      );
    }
  }
  layers.add(l4);

  // L5 (opt-in).
  LayerResult l5;
  if (!req.runProjectTests) {
    l5 = const LayerResult(
      layer: 'L5',
      status: LayerStatus.skipped,
      cap: AssuranceLabel.review,
      reason: 'project tests not requested',
    );
  } else {
    try {
      if (req.testRunner == null) {
        stderr.writeln(
          "warning: running this repository's tests (--allow-tests): executes project code with no OS sandbox.",
        );
      }
      final TestOutcome o = await (req.testRunner ?? defaultTestRunner)(req)
          .timeout(req.layerTimeout);
      if (o.newFailures.isNotEmpty) {
        l5 = LayerResult(
          layer: 'L5',
          status: LayerStatus.failed,
          cap: AssuranceLabel.unsafe,
          reason: 'newly failing test(s)',
          details: o.newFailures,
        );
        hazards.add(
          Hazard(
            'new-test-failure',
            HazardSeverity.hard,
            o.newFailures.join('; '),
            layer: 'L5',
          ),
        );
      } else if (o.timedOut || o.selected.isEmpty) {
        l5 = LayerResult(
          layer: 'L5',
          status: LayerStatus.inconclusive,
          cap: AssuranceLabel.review,
          reason: o.note ?? 'no usable test evidence',
        );
      } else if (!o.covered) {
        l5 = LayerResult(
          layer: 'L5',
          status: LayerStatus.inconclusive,
          cap: AssuranceLabel.review,
          reason: 'tests green but changed code is not referenced by a selected test (uncovered)',
          details: o.selected,
        );
      } else {
        l5 = LayerResult(
          layer: 'L5',
          status: LayerStatus.passed,
          cap: AssuranceLabel.tested,
          reason: '${o.selected.length} test file(s) green and covering',
          details: <String>[
            ...o.selected,
            if (o.flaky.isNotEmpty) 'flaky: ${o.flaky.join(', ')}',
          ],
        );
      }
    } on Object catch (e) {
      l5 = LayerResult(
        layer: 'L5',
        status: LayerStatus.skipped,
        cap: AssuranceLabel.review,
        reason: 'test run failed: $e',
      );
    }
  }
  layers.add(l5);

  final AssuranceLabel label = combine(
    l1: l1,
    l2: tc.result,
    hazards: hazards,
    l4: l4,
    l5: l5,
  );
  layers.sort((LayerResult a, LayerResult b) => a.layer.compareTo(b.layer));
  return Assurance(
    label: label,
    layers: layers,
    hazards: hazards,
    paramNotes: notes,
  );
}

/// Notes for dropping/inlining arguments at this call site (single-site view
/// of the parameter optimiser).
List<String> parameterNotes(AssureRequest req, UtilSig util) {
  final List<String> out = <String>[];
  final WrappedSnippet w = wrapSnippet(req.replacement);
  if (w.hasErrors) return out;
  final RegExp call = RegExp('\\b${RegExp.escape(util.name)}\\s*\\(');
  if (!call.hasMatch(req.replacement)) return out;
  for (final UtilParam p in util.params) {
    if (p.isNamed) {
      final RegExpMatch? m = RegExp(
        '\\b${RegExp.escape(p.name)}\\s*:\\s*([^,)]+)',
      ).firstMatch(req.replacement);
      if (m != null) {
        final String v = m.group(1)!.trim();
        if (p.defaultText != null && v == p.defaultText)
          out.add('named argument `${p.name}: $v` equals the default: drop it');
        if (v == 'true' || v == 'false')
          out.add(
            '`${p.name}: $v` is a boolean flag: prefer a dedicated wrapper',
          );
      }
    }
  }
  return out;
}

/// Writes the assessment into a finding map (backward compatible: only adds
/// `fix.assurance`, and only ever tightens `fix.safety`).
void applyAssuranceToFinding(Map<String, dynamic> finding, Assurance a) {
  final Object? existing = finding['fix'];
  final Map<String, dynamic> fix = existing is Map<String, dynamic>
      ? existing
      : <String, dynamic>{};
  finding['fix'] = fix;
  const List<String> tiers = <String>['safe', 'review', 'unsafe'];
  final String cur = (fix['safety'] as String?) ?? 'safe';
  final int ci = tiers.contains(cur) ? tiers.indexOf(cur) : 2;
  final int ni = tiers.indexOf(a.safety);
  fix['safety'] = tiers[ni > ci ? ni : ci];
  fix['assurance'] = <String, dynamic>{
    'label': a.label.text,
    'layers': a.layers.map((LayerResult l) => l.toJson()).toList(),
    'hazards': a.hazards.map((Hazard h) => h.toJson()).toList(),
    if (a.paramNotes.isNotEmpty) 'paramNotes': a.paramNotes,
  };
}
