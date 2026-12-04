/// `saropa_scan explain <file>:<line> | <ruleId>`.
library;

import 'dart:io';

import 'package:args/args.dart';

import '../config.dart';
import '../explain/explain.dart';
import '../runner_api.dart';
import 'diag_common.dart';

Map<String, dynamic> explanationToJson(
  Explanation x, {
  List<String> notes = const <String>[],
}) =>
    <String, dynamic>{
      'file': x.file,
      'line': x.line,
      'normalised': x.lineTokens,
      'flagged': x.flagged,
      'notes': notes,
      'rules': <Map<String, dynamic>>[
        for (final r in x.rules)
          <String, dynamic>{
            'ruleId': r.entry.id,
            'survived': r.survived,
            'pattern': r.entry.pattern,
            'replacement': r.entry.replacement,
            'confidence': r.entry.confidence,
            'safety': r.entry.safety,
            // Why the rule exists, alongside how it matched.
            'why': r.entry.why,
            'tokenStart': r.tokenStart,
            'tokenEnd': r.tokenEnd,
            'tokens': r.tokens,
            'holes': r.holes,
            'steps': <Map<String, dynamic>>[
              for (final s in r.steps) s.toJson()
            ],
          },
      ],
    };

class ExplainCommand implements SubcommandRunner {
  @override
  String get name => 'explain';
  @override
  String get description =>
      'Explain why a location is flagged (explain <file>:<line>) or what a rule does (explain <ruleId>)';

  @override
  void configure(ArgParser parser) => addDiagFlags(parser);

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final json = args['json'] == true;
    if (args.rest.isEmpty) {
      c.err.writeln(
        'Usage: saropa_scan explain <file>:<line> | <ruleId> [--json]',
      );
      return 2;
    }
    final arg = args.rest.first;
    final loc = parseFileLine(arg);
    if (loc == null) return _explainRule(arg, c, json);
    final t = resolveTarget(c, loc.path, rootOverride: args['root'] as String?);
    if (t == null) {
      c.err.writeln(
        'File not found: ${loc.path} (cwd ${Directory.current.path}).',
      );
      return 2;
    }
    final String source;
    try {
      source = File(t.file).readAsStringSync();
    } on FileSystemException catch (e) {
      c.err.writeln('Cannot read ${t.file}: ${e.message}');
      return 2;
    }
    final lineCount = '\n'.allMatches(source).length + 1;
    if (loc.line > lineCount) {
      c.err.writeln(
        '${t.rel} has only $lineCount lines; asked for line ${loc.line}.',
      );
      return 2;
    }
    final cfg = t.config;
    final notes = <String>[];
    final excl = excludingGlob(
      t.rel,
      cfg.exclude,
      (g, path) => globToRegExp(g).hasMatch(path),
    );
    if (excl != null)
      notes.add('file is excluded by glob `$excl`: a scan never looks at it');
    if (cfg.include.isNotEmpty &&
        !cfg.include.any(
          (i) => t.rel == i || t.rel.startsWith(i.endsWith('/') ? i : '$i/'),
        )) {
      notes.add(
        'file is outside config `include` (${cfg.include.join(', ')}): a scan from the root skips it',
      );
    }
    final low = excludingGlob(
      t.rel,
      cfg.lowPriority,
      (g, path) => globToRegExp(g).hasMatch(path),
    );
    if (low != null) {
      notes.add(
        'low-priority glob `$low` (mode ${cfg.lowPriorityMode}'
        '${cfg.lowPriorityMode == 'low' ? ', confidence x${cfg.lowPriorityFactor}, severity info, fixes need review' : ''})',
      );
    }
    final x = explainAt(
      source,
      t.rel,
      loc.line,
      c.catalog,
      severities: cfg.severities,
      ignoreRules: cfg.ignoreRules,
      minConfidence: cfg.minConfidence,
    );
    if (json) {
      writeJson(c.out, explanationToJson(x, notes: notes));
    } else {
      for (final n in notes) {
        c.out.writeln('note: $n');
      }
      c.out.write(x.render());
      if (x.rules.isEmpty) {
        final unit = tryNormalize(source);
        if (unit != null) {
          for (final m in closestRules(unit, c.catalog, loc.line)) {
            c.out.writeln('  closest: $m');
          }
        }
      }
    }
    return x.flagged ? 1 : 0;
  }

  int _explainRule(String id, RunContext c, bool json) {
    final matches = c.catalog.where((e) => e.id == id).toList();
    if (matches.isEmpty) {
      final near = c.catalog
          .where((e) => e.id.contains(id) || id.contains(e.id))
          .take(5)
          .map((e) => e.id)
          .toList();
      c.err.writeln(
        'Unknown rule or location "$id" (expected <file>:<line> or a rule id).'
        '${near.isEmpty ? '' : ' Did you mean: ${near.join(', ')}?'}',
      );
      return 2;
    }
    if (json) {
      writeJson(c.out, <String, dynamic>{
        'rules': <Map<String, dynamic>>[for (final e in matches) e.toJson()],
        'suppress': '// saropa_scan:ignore $id',
      });
      return 0;
    }
    for (final e in matches) {
      c.out
        ..writeln(
          '${e.id}  (${e.matcher}, confidence ${e.confidence}, tier ${e.safety})',
        )
        ..writeln('  util:        ${e.util}')
        ..writeln('  import:      ${e.import.isEmpty ? '(none)' : e.import}');
      if (e.message.isNotEmpty) c.out.writeln('  message:     ${e.message}');
      // The reason is the first thing a user asking "explain <rule>" wants.
      if (e.why.isNotEmpty) c.out.writeln('  why:         ${e.why}');
      if (e.pattern.isNotEmpty) c.out.writeln('  pattern:     ${e.pattern}');
      if (e.replacement != null)
        c.out.writeln('  replacement: ${e.replacement}');
      if (e.receiverType.isNotEmpty)
        c.out.writeln('  receiver:    ${e.receiverType}');
      if (e.notes.isNotEmpty) c.out.writeln('  notes:       ${e.notes}');
    }
    c.out.writeln(
      '  suppress:    // saropa_scan:ignore $id   (or ignore: [$id] in $configFileName)',
    );
    return 0;
  }
}
