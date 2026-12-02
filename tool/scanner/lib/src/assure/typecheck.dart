/// L2: apply the edit to an in-memory overlay and resolve with the analyzer;
/// new errors/warnings and static type changes are reported.
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/diagnostic/diagnostic.dart' show Severity;
import 'package:analyzer/error/error.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:path/path.dart' as p;

import 'assure_types.dart';

/// L2 output plus the pristine resolved unit for L3.
class TypeCheck {
  TypeCheck(this.result, this.hazards, this.pristine);
  final LayerResult result;
  final List<Hazard> hazards;
  final CompilationUnit? pristine;
}

/// AnalysisError codes that mean types or reachability changed.
bool isSemanticCode(String code) =>
    code.startsWith('undefined_') ||
    const <String>{
      'argument_type_not_assignable',
      'invalid_assignment',
      'unnecessary_null_comparison',
      'dead_code',
      'unused_result',
      'return_of_invalid_type',
      'invalid_override',
      'non_bool_condition',
      'invocation_of_non_function',
    }.contains(code);

String? _sdkPath() {
  final String? env = Platform.environment['DART_SDK'];
  if (env != null && Directory(p.join(env, 'lib', '_internal')).existsSync())
    return env;
  final String exe = Platform.resolvedExecutable;
  if (p.basenameWithoutExtension(exe) == 'dart') return null;
  for (final String dir in (Platform.environment['PATH'] ?? '').split(
    Platform.isWindows ? ';' : ':',
  )) {
    final File dart = File(
      p.join(dir, Platform.isWindows ? 'dart.exe' : 'dart'),
    );
    if (dart.existsSync()) {
      final String sdk = p.dirname(p.dirname(dart.resolveSymbolicLinksSync()));
      if (Directory(p.join(sdk, 'lib', '_internal')).existsSync()) return sdk;
    }
  }
  return null;
}

String _key(AnalysisError e) =>
    '${e.errorCode.name.toLowerCase()}|${e.message}';

List<AnalysisError> _gating(List<AnalysisError> all) => all
    .where(
      (AnalysisError e) =>
          e.severity == Severity.error || e.severity == Severity.warning,
    )
    .toList();

/// Edits [source] with the replacement and an import if needed.
String applyEdit(AssureRequest req) {
  var out = req.source.replaceRange(req.start, req.end, req.replacement);
  final String? uri = req.importUri;
  if (uri != null && !out.contains("'$uri'") && !out.contains('"$uri"')) {
    final Iterable<RegExpMatch> imports = RegExp(
      r'^import\s+[^;]+;\s*$',
      multiLine: true,
    ).allMatches(out);
    final String line = "import '$uri';\n";
    if (imports.isEmpty) {
      out = '$line$out';
    } else {
      out = out.replaceRange(
        imports.last.end,
        imports.last.end,
        '\n$line'.trimRight(),
      );
    }
  }
  return out;
}

Future<TypeCheck> runTypeCheck(AssureRequest req) async {
  LayerResult skip(String why) => LayerResult(
        layer: 'L2',
        status: LayerStatus.skipped,
        cap: AssuranceLabel.review,
        reason: why,
      );
  if (!req.resolve)
    return TypeCheck(skip('resolution disabled'), const <Hazard>[], null);
  final String? path = req.filePath;
  final String? root = req.projectRoot;
  if (path == null || root == null)
    return TypeCheck(skip('no filePath/projectRoot'), const <Hazard>[], null);
  final String abs = p.normalize(p.absolute(path));
  final OverlayResourceProvider overlay = OverlayResourceProvider(
    PhysicalResourceProvider.INSTANCE,
  );
  try {
    final AnalysisContextCollection coll = AnalysisContextCollection(
      includedPaths: <String>[p.normalize(p.absolute(root))],
      resourceProvider: overlay,
      sdkPath: _sdkPath(),
    );
    final AnalysisContext ctx = coll.contextFor(abs);
    // Pristine = the caller's text, not necessarily what is on disk.
    overlay.setOverlay(abs, content: req.source, modificationStamp: 1);
    ctx.changeFile(abs);
    await ctx.applyPendingFileChanges();
    final SomeResolvedUnitResult before =
        await ctx.currentSession.getResolvedUnit(abs);
    if (before is! ResolvedUnitResult)
      return TypeCheck(skip('file did not resolve'), const <Hazard>[], null);

    final String edited = applyEdit(req);
    overlay.setOverlay(abs, content: edited, modificationStamp: 2);
    ctx.changeFile(abs);
    await ctx.applyPendingFileChanges();
    final SomeResolvedUnitResult after =
        await ctx.currentSession.getResolvedUnit(abs);
    if (after is! ResolvedUnitResult)
      return TypeCheck(
        skip('edited file did not resolve'),
        const <Hazard>[],
        before.unit,
      );

    final Map<String, int> pool = <String, int>{};
    for (final AnalysisError e in _gating(before.errors)) {
      pool[_key(e)] = (pool[_key(e)] ?? 0) + 1;
    }
    final List<AnalysisError> fresh = <AnalysisError>[];
    for (final AnalysisError e in _gating(after.errors)) {
      final int n = pool[_key(e)] ?? 0;
      if (n > 0) {
        pool[_key(e)] = n - 1;
      } else {
        fresh.add(e);
      }
    }
    final List<Hazard> hz = <Hazard>[];
    final List<String> details = fresh
        .map(
          (AnalysisError e) =>
              '${e.errorCode.name.toLowerCase()}: ${e.message}',
        )
        .toList();
    var semantic = false;
    for (final AnalysisError e in fresh) {
      final String c = e.errorCode.name.toLowerCase();
      final bool sem = isSemanticCode(c);
      semantic |= sem;
      hz.add(
        Hazard(
          'new-diagnostic:$c',
          sem ? HazardSeverity.hard : HazardSeverity.review,
          e.message,
          layer: 'L2',
        ),
      );
    }
    _compareTypes(req, before, after, edited, hz);
    final bool typeHard = hz.any(
      (Hazard h) => h.layer == 'L2' && h.severity == HazardSeverity.hard,
    );
    if (semantic || typeHard) {
      return TypeCheck(
        LayerResult(
          layer: 'L2',
          status: LayerStatus.failed,
          cap: AssuranceLabel.unsafe,
          reason: 'new semantic diagnostic or type change',
          details: details,
        ),
        hz,
        before.unit,
      );
    }
    if (fresh.isNotEmpty || hz.any((Hazard h) => h.layer == 'L2')) {
      return TypeCheck(
        LayerResult(
          layer: 'L2',
          status: LayerStatus.failed,
          cap: AssuranceLabel.review,
          reason: 'new diagnostic or type difference',
          details: details,
        ),
        hz,
        before.unit,
      );
    }
    return TypeCheck(
      const LayerResult(
        layer: 'L2',
        status: LayerStatus.passed,
        cap: AssuranceLabel.proven,
        reason: 'no new errors or warnings; static type unchanged',
      ),
      hz,
      before.unit,
    );
  } on Object catch (e) {
    return TypeCheck(skip('analyzer failed: $e'), const <Hazard>[], null);
  } finally {
    overlay.removeOverlay(abs);
  }
}

Expression? _exprAt(CompilationUnit u, int start, int end) {
  Expression? best;
  void walk(AstNode n) {
    if (n.offset > start || n.end < end) return;
    if (n is Expression &&
        n.offset == start &&
        n.end == end &&
        n is! ParenthesizedExpression) best = n;
    for (final c in n.childEntities) {
      if (c is AstNode) walk(c);
    }
  }

  walk(u);
  return best;
}

void _compareTypes(
  AssureRequest req,
  ResolvedUnitResult before,
  ResolvedUnitResult after,
  String edited,
  List<Hazard> hz,
) {
  final Expression? a = _exprAt(before.unit, req.start, req.end);
  if (a == null) return;
  final int shift = edited.indexOf(req.replacement, req.start > 0 ? 0 : 0);
  final int s2 = shift < 0
      ? req.start
      : (edited.startsWith(req.replacement, req.start) ? req.start : shift);
  final Expression? b = _exprAt(after.unit, s2, s2 + req.replacement.length) ??
      _exprAt(after.unit, s2, s2 + req.replacement.trimRight().length);
  final DartType? ta = a.staticType;
  final DartType? tb = b?.staticType;
  if (ta == null || tb == null) return;
  final String sa = ta.getDisplayString();
  final String sb = tb.getDisplayString();
  if (sa == sb) return;
  if (tb is DynamicType && ta is! DynamicType) {
    hz.add(
      Hazard(
        'dynamic-result',
        HazardSeverity.hard,
        'static type became dynamic ($sa -> dynamic)',
        layer: 'L2',
      ),
    );
  } else if (after.typeSystem.isSubtypeOf(tb, ta)) {
    hz.add(
      Hazard(
        'type-narrowed',
        HazardSeverity.note,
        'static type narrowed $sa -> $sb',
        layer: 'L2',
      ),
    );
  } else if (before.typeSystem.isSubtypeOf(ta, tb)) {
    hz.add(
      Hazard(
        'type-widened',
        HazardSeverity.hard,
        'static type widened $sa -> $sb (changes `is`/overload behaviour)',
        layer: 'L2',
      ),
    );
  } else {
    hz.add(
      Hazard(
        'type-changed',
        HazardSeverity.review,
        'static type changed $sa -> $sb',
        layer: 'L2',
      ),
    );
  }
}
