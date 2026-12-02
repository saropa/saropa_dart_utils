/// `saropa_scan why-not <ruleId> <file>:<line>`.
library;

import 'dart:io';

import 'package:args/args.dart';

import '../explain/explain.dart';
import '../match/token_matcher.dart';
import '../runner_api.dart';
import 'diag_common.dart';

Map<String, dynamic> nearMissToJson(NearMiss n) => <String, dynamic>{
      'ruleId': n.ruleId,
      'line': n.line,
      'matches': n.reason == 'matches',
      'reason': n.reason,
      'alignedPercent': (n.score * 100).round(),
      'matchedTokens': n.matched,
      'patternTokens': n.patternLength,
      'expected': n.expected,
      'actual': n.actual,
      'text': n.toString(),
    };

class WhyNotCommand implements SubcommandRunner {
  @override
  String get name => 'why-not';
  @override
  String get description =>
      'Explain why a rule did not match at a location: why-not <ruleId> <file>:<line>';

  @override
  void configure(ArgParser parser) => addDiagFlags(parser);

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final json = args['json'] == true;
    final rest = args.rest;
    // Accept `why-not <rule> <file:line>` and `why-not <file:line>` (closest rules).
    String? ruleId;
    String? where;
    if (rest.length >= 2) {
      ruleId = rest[0];
      where = rest[1];
    } else if (rest.length == 1) {
      where = rest[0];
    }
    final loc = where == null ? null : parseFileLine(where);
    if (loc == null) {
      c.err.writeln(
        'Usage: saropa_scan why-not <ruleId> <file>:<line> [--json]',
      );
      return 2;
    }
    final t = resolveTarget(c, loc.path, rootOverride: args['root'] as String?);
    if (t == null) {
      c.err.writeln(
        'File not found: ${loc.path} (cwd ${Directory.current.path}).',
      );
      return 2;
    }
    final source = File(t.file).readAsStringSync();
    final unit = tryNormalize(source);
    if (unit == null) {
      c.err.writeln('${t.rel} could not be parsed.');
      return 2;
    }
    if (ruleId == null) {
      final near = closestRules(unit, c.catalog, loc.line);
      if (json) {
        writeJson(c.out, <String, dynamic>{
          'file': t.rel,
          'line': loc.line,
          'closest': <Map<String, dynamic>>[
            for (final n in near) nearMissToJson(n),
          ],
        });
      } else {
        c.out.writeln('${t.rel}:${loc.line}  closest rules:');
        for (final n in near) {
          c.out.writeln('  $n');
        }
        if (near.isEmpty)
          c.out.writeln('  (no token rule aligns anywhere near this line)');
      }
      return 0;
    }
    final entries = c.catalog.where((e) => e.id == ruleId).toList();
    if (entries.isEmpty) {
      final near = c.catalog
          .where((e) => e.id.contains(ruleId!) || ruleId.contains(e.id))
          .take(5)
          .map((e) => e.id);
      c.err.writeln(
        'Unknown rule "$ruleId".${near.isEmpty ? '' : ' Did you mean: ${near.join(', ')}?'}',
      );
      return 2;
    }
    final entry = entries.firstWhere(
      (e) => e.isMatchable,
      orElse: () => entries.first,
    );
    final doc = <String, dynamic>{
      'file': t.rel,
      'line': loc.line,
      'ruleId': ruleId,
      'matcher': entry.matcher,
    };
    final lines = <String>[];
    if (entry.matcher == 'regex') {
      final lineText = _lineText(source, loc.line);
      final re = RegExp(entry.pattern);
      final m = re.firstMatch(lineText);
      doc['regex'] = entry.pattern;
      doc['lineMatches'] = m != null;
      lines.add(
        'regex rule: `${entry.pattern}` ${m != null ? 'matches' : 'does not match'} line ${loc.line}',
      );
    } else if (!entry.isMatchable || entry.matcher != 'tokens') {
      doc['reason'] = 'reference-only';
      lines.add(
        '${entry.id} is a reference entry (matcher ${entry.matcher}); it never matches code.',
      );
    } else {
      final pat = CompiledPattern.compile(entry.pattern);
      if (pat == null) {
        doc['reason'] = 'pattern-not-compilable';
        lines.add(
          'pattern `${entry.pattern}` does not compile (too short or unsupported).',
        );
      } else {
        final n = nearestMiss(unit, entry, pat, loc.line);
        if (n == null) {
          doc['reason'] = 'no-tokens';
          lines.add('no tokens on lines ${loc.line - 1}..${loc.line + 1}.');
        } else {
          doc.addAll(nearMissToJson(n));
          lines.add(n.toString());
          if (n.reason == 'matches') {
            lines.add(
              'The rule does match: run `explain ${t.rel}:${loc.line}` to see which guard dropped it, if any.',
            );
          }
        }
      }
    }
    if (json) {
      writeJson(c.out, doc);
    } else {
      c.out.writeln('${t.rel}:${loc.line}  rule $ruleId');
      for (final l in lines) {
        c.out.writeln('  $l');
      }
    }
    return 0;
  }
}

String _lineText(String source, int line) {
  final ls = source.split('\n');
  return line <= ls.length ? ls[line - 1] : '';
}
