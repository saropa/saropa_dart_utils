/// Ready-to-submit upstream pack for saropa_dart_utils: a library-style test file
/// plus an ISSUE.md per util member. Opt-in, scrubbed, never posted anywhere.
library;

import 'package:path/path.dart' as p;

import 'delta.dart';
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

/// Heuristics that decide whether project data may leave the project.
class Scrubber {
  Scrubber(Iterable<String> projectWords)
      : words = <String>{
          for (final w in projectWords)
            if (w.trim().length >= 3) w.toLowerCase(),
        };

  final Set<String> words;

  static final List<RegExp> _pii = <RegExp>[
    RegExp(r'[^\s@]+@[^\s@]+\.[^\s@]+'),
    RegExp(r'https?://', caseSensitive: false),
    RegExp(r'\+?\d[\d\s().-]{7,}\d'),
    RegExp(r'\d{6,}'),
    RegExp(r'[A-Za-z0-9_\-]{24,}'),
    RegExp(r'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b'),
    RegExp(r'[/\\][\w.-]+[/\\][\w.-]+'),
    RegExp(r'[A-Za-z]:\\'),
  ];

  bool mentionsProject(String s) {
    final l = s.toLowerCase();
    return words.any(l.contains);
  }

  /// True when [literal] looks like personal / project data.
  bool isPii(String literal) =>
      mentionsProject(literal) || _pii.any((r) => r.hasMatch(literal));

  String clean(String s) {
    var out = s;
    for (final w in words) {
      out = out.replaceAll(
        RegExp(RegExp.escape(w), caseSensitive: false),
        'the helper',
      );
    }
    return out;
  }
}

class UpstreamCase {
  UpstreamCase(this.title, this.inputs, this.out, this.classes);
  final String title;
  final List<String> inputs;
  final String out;
  final List<String> classes;
}

class UpstreamCandidate {
  UpstreamCandidate(
    this.utilId,
    this.member,
    this.import,
    this.template,
    this.cases,
    this.dropped, [
    this.getter = false,
  ]);
  final String utilId;
  final String member;
  final String import;
  final String? template;
  final List<UpstreamCase> cases;
  final int dropped;
  final bool getter;
}

String? _callExpr(
  String member,
  String? template,
  List<String> inputs, {
  bool getter = false,
}) {
  if (inputs.any((i) => RegExp(r'^[A-Za-z_]\w*:\s').hasMatch(i))) {
    // Named args: only the receiver-less/extension fallback supports them.
    final pos =
        inputs.where((i) => !RegExp(r'^[A-Za-z_]\w*:\s').hasMatch(i)).toList();
    final named =
        inputs.where((i) => RegExp(r'^[A-Za-z_]\w*:\s').hasMatch(i)).toList();
    if (template != null || pos.isEmpty) return null;
    return '${pos.first}.$member(${<String>[
      ...pos.skip(1),
      ...named
    ].join(', ')})';
  }
  if (template != null && template.contains(r'$')) {
    var t = template;
    for (var i = inputs.length; i >= 1; i--) {
      t = t.replaceAll('\$$i', inputs[i - 1]);
    }
    return RegExp(r'\$[1-9A-F]').hasMatch(t) ? null : t;
  }
  if (getter && inputs.length == 1) return '${inputs.first}.$member';
  if (inputs.isEmpty) return '$member()';
  return '${inputs.first}.$member(${inputs.skip(1).join(', ')})';
}

String _matcher(String out) {
  switch (out) {
    case 'null':
      return 'isNull';
    case 'true':
      return 'isTrue';
    case 'false':
      return 'isFalse';
    case 'isEmpty':
      return 'isEmpty';
  }
  if (out == 'throws') return 'throwsA(anything)';
  if (out.startsWith('throws:')) return 'throwsA(isA<${out.substring(7)}>())';
  if (RegExp(r'^[a-z]\w*$').hasMatch(out) && out != 'null')
    return out; // isNotNull, anything, ...
  if (RegExp(r'^[a-z]\w*(<[^>]*>)?\(').hasMatch(out))
    return out; // contains('x'), closeTo(1, 2)
  return out;
}

String _unitLine(UpstreamCase c, String call, bool throwsCase) {
  final m = _matcher(c.out);
  final actual = throwsCase ? '() => $call' : call;
  final title = _dartString(c.title);
  final line = "    test($title, () => expect($actual, $m));";
  return line.length <= 100
      ? line
      : "    test(\n      $title,\n      () => expect($actual, $m),\n    );";
}

String _dartString(String s) => s.contains("'")
    ? '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"').replaceAll(r'$', r'\$')}"'
    : "'${s.replaceAll(r'\', r'\\').replaceAll(r'$', r'\$')}'";

String _describe(String lit) {
  if (lit == "''") return 'an empty string';
  if (lit == 'null') return 'null';
  if (lit == '[]') return 'an empty list';
  if (lit.startsWith("'") &&
      lit.length > 2 &&
      lit.substring(1, lit.length - 1).trim().isEmpty)
    return 'a whitespace-only string';
  return lit.length > 24 ? '${lit.substring(0, 21)}...' : lit;
}

String _titleFor(
  TestDelta d,
  Map<String, dynamic> c,
  String member,
  List<String> localNames,
  Scrubber s,
) {
  final classes =
      (jsonOpt<List<dynamic>>(c, 'classes') ?? <dynamic>[]).cast<String>();
  final out = jsonReq<String>(c, 'out');
  final ins = (jsonReq<List<dynamic>>(c, 'in')).cast<String>();
  var user = d.test.title.trim();
  for (final n in localNames) {
    user = user.replaceAll(RegExp('\\b${RegExp.escape(n)}\\b'), member);
  }
  user = s.clean(user);
  final usable = user.isNotEmpty &&
      !s.isPii(user) &&
      user.length <= 80 &&
      !user.contains('\n');
  if (usable) {
    var t = user[0].toLowerCase() + user.substring(1);
    t = t.replaceFirst(
      RegExp('^${RegExp.escape(member)}\\s+(returns?|should return)\\s+'),
      'return ',
    );
    if (!t.startsWith('should')) t = 'should $t';
    return t;
  }
  final what = switch (out) {
    'null' => 'null',
    'true' => 'true',
    'false' => 'false',
    'isEmpty' => 'an empty result',
    _ when out.startsWith('throws') => 'throw',
    _ => out.length > 24 ? 'the expected value' : out,
  };
  final verb = out.startsWith('throws') ? what : 'return $what';
  final inDesc = ins.isEmpty ? 'no input' : _describe(ins.first);
  return 'should $verb when input is $inDesc${classes.isEmpty ? '' : ' (${classes.join(', ')})'}';
}

/// Collects scrubbed candidates (direct-mapped upstream-candidate tests only).
List<UpstreamCandidate> collectCandidates(
  TestsDeltaResult result, {
  Scrubber? scrubber,
  Set<String> only = const <String>{},
}) {
  final s = scrubber ?? Scrubber(<String>[]);
  final byUtil = <String, UpstreamCandidate>{};
  final seen = <String, Set<String>>{};
  for (final r in result.records) {
    final tg = r.target;
    if (only.isNotEmpty &&
        !only.contains(tg.utilId) &&
        !only.contains(findingHash(tg.finding)) &&
        !only.contains(tg.utilMember)) {
      continue;
    }
    if (tg.utilImport.isEmpty) continue;
    for (final d in r.deltas) {
      if (d.cls != 'upstream-candidate' || d.indirect) continue;
      final cand = byUtil.putIfAbsent(
        tg.utilId,
        () => UpstreamCandidate(
          tg.utilId,
          tg.utilMember,
          tg.utilImport,
          tg.template,
          <UpstreamCase>[],
          0,
          tg.getter,
        ),
      );
      for (final c in d.cases.where((c) => c['status'] == 'novel')) {
        final ins = (jsonReq<List<dynamic>>(c, 'in')).cast<String>();
        final out = jsonReq<String>(c, 'out');
        final key = '${ins.join('\u0001')}=>$out';
        if (!(seen[tg.utilId] ??= <String>{}).add(key)) continue;
        if (ins.any(s.isPii) ||
            s.isPii(out) ||
            _callExpr(tg.utilMember, tg.template, ins, getter: tg.getter) ==
                null) {
          byUtil[tg.utilId] = UpstreamCandidate(
            cand.utilId,
            cand.member,
            cand.import,
            cand.template,
            cand.cases,
            cand.dropped + 1,
            cand.getter,
          );
          continue;
        }
        final title = _titleFor(
            d,
            c,
            tg.utilMember,
            <String>[
              if (tg.localName != null) tg.localName!,
            ],
            s);
        final live = byUtil[tg.utilId]!;
        var t = title;
        var n = 2;
        while (live.cases.any((x) => x.title == t)) {
          t = '$title ($n)';
          n++;
        }
        live.cases.add(
          UpstreamCase(
            t,
            ins,
            out,
            (jsonOpt<List<dynamic>>(c, 'classes') ?? <dynamic>[])
                .cast<String>(),
          ),
        );
      }
    }
  }
  return <UpstreamCandidate>[
    for (final c in byUtil.values)
      if (c.cases.isNotEmpty || c.dropped > 0) c,
  ];
}

/// Test file text in this repo's style (flutter_test, group per member, 'should ...' titles).
String renderTestFile(UpstreamCandidate c) {
  final b = StringBuffer()
    ..writeln(
      '// Candidate test coverage for ${c.member}, contributed from a downstream project.',
    )
    ..writeln(
      '// Provenance: user-authored cases, scrubbed of project names and PII-looking values,',
    )
    ..writeln('// reviewed and confirmed by the contributor before submission.')
    ..writeln("import 'package:flutter_test/flutter_test.dart';")
    ..writeln("import '${c.import}';")
    ..writeln()
    ..writeln('void main() {')
    ..writeln("  group('${c.member}', () {");
  for (final k in c.cases) {
    final call = _callExpr(c.member, c.template, k.inputs, getter: c.getter)!;
    b.writeln(
      _unitLine(
        k,
        call,
        k.out.startsWith('throws'),
      ).replaceFirst(RegExp(r'^    '), '    '),
    );
  }
  b
    ..writeln('  });')
    ..writeln('}');
  return b.toString();
}

String renderIssue(UpstreamCandidate c) {
  final classes = <String>{for (final k in c.cases) ...k.classes}.toList()
    ..sort();
  final inputClass = classes.isEmpty ? 'additional inputs' : classes.join(', ');
  final title = 'Add test coverage: ${c.member} for $inputClass';
  final b = StringBuffer()
    ..writeln('# $title')
    ..writeln()
    ..writeln(
      '`${c.utilId}` has no test for the input classes below. A downstream project asserts the behaviour in the table;',
    )
    ..writeln(
      'the cases are in `test/` of this pack, in the library test style.',
    )
    ..writeln()
    ..writeln('| # | Input | Expected | Input class |')
    ..writeln('|---|---|---|---|');
  var i = 1;
  for (final k in c.cases) {
    b.writeln(
      '| ${i++} | `${k.inputs.join(', ').replaceAll('|', r'\|')}` | `${k.out.replaceAll('|', r'\|')}` | ${k.classes.join(', ')} |',
    );
  }
  b
    ..writeln()
    ..writeln(
      'Status against the current util: **not run** by saropa_scan. Run `flutter test` on the new file in a',
    )
    ..writeln(
      'saropa_dart_utils checkout. If every case passes this is a coverage-only PR; if a case fails, it is a bug report',
    )
    ..writeln('(reframe the title as "Bug: ${c.member} ...").')
    ..writeln()
    ..writeln(
      'Provenance: user-authored test content, scrubbed of project names and PII-looking values (${c.dropped} case(s) dropped by the scrubber).',
    )
    ..writeln()
    ..writeln('Prefilled command (shown, never executed by saropa_scan):')
    ..writeln()
    ..writeln('```')
    ..writeln(
      'gh issue create --repo saropa/saropa_dart_utils --title "$title" --body-file ISSUE.md',
    )
    ..writeln('```');
  return b.toString();
}

/// Relative pack paths -> contents.
Map<String, String> buildPack(List<UpstreamCandidate> cands) {
  final files = <String, String>{};
  final used = <String>{};
  for (final c in cands) {
    if (c.cases.isEmpty) continue;
    var dir = c.member;
    var n = 2;
    while (!used.add(dir)) {
      dir = '${c.member}_$n';
      n++;
    }
    final rel = c.import.replaceFirst(RegExp(r'^package:[^/]+/'), '');
    final testPath =
        'test/${p.posix.dirname(rel) == '.' ? '' : '${p.posix.dirname(rel)}/'}${p.posix.basenameWithoutExtension(rel)}_test.dart';
    files['$dir/$testPath'] = renderTestFile(c);
    files['$dir/ISSUE.md'] = renderIssue(c);
  }
  files['README.md'] = <String>[
    '# Upstream test pack',
    '',
    'Generated locally by saropa_scan. Nothing was posted. Review every file, confirm the cases are yours to share,',
    'then copy the `test/` files into a saropa_dart_utils checkout and open the issue/PR yourself.',
    '',
    for (final c in cands.where((c) => c.cases.isNotEmpty))
      '- ${c.utilId}: ${c.cases.length} case(s)',
    '',
  ].join('\n');
  return files;
}
