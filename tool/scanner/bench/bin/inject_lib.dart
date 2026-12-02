/// Builds the library-duplication benchmark: "project" source files that
/// re-implement saropa_dart_utils members under controlled mutations, plus
/// decoys, with ground truth for `score_lib.dart`.
///
///   dart run bench/bin/inject_lib.dart --out /tmp/libbench --seed 1 \
///       [--lib /path/to/saropa_dart_utils/lib] [--members 150] [--per-op 16] [--decoys 100]
///
/// Layout of --out:
///   corpus/lib/<operator>/cases_N.dart   project code (no import of the library)
///   corpus/pubspec.yaml                  makes the corpus a package root
///   truth.json                           ground truth (one entry per case / decoy)
///   members.json                         the selected library members
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:analyzer/dart/ast/ast.dart' show BlockFunctionBody;
import 'package:args/args.dart';

import '../src/cli_args.dart';
import '../src/libmembers.dart';

/// One operator: produces project code for a member.
class _Op {
  const _Op(this.name, this.type, this.expect, this.make);
  final String name;
  final String type; // T1..T4
  final String expect; // match | diverge
  final _Case? Function(LibMember m, Random rng, String fname) make;
}

class _Case {
  _Case(this.code, this.call, {this.regionStart = 0, int? regionEnd})
      : regionEnd = regionEnd ?? '\n'.allMatches(code.trimRight()).length;
  final String code;
  final String call;
  final int regionStart, regionEnd; // 0-based lines within code
}

int _h(String s) => s.codeUnits.fold(7, (a, c) => (a * 31 + c) & 0x3fffffff);

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

_Case? _fromFn(Fn? f) => f == null ? null : _Case(f.text, f.expectedCall);

final List<_Op> _ops = [
  _Op('exact', 'T1', 'match', (m, r, n) => _fromFn(canonical(m, fname: n))),
  _Op('reformat', 'T1', 'match', (m, r, n) {
    final c = canonical(m, fname: n);
    return c == null ? null : _fromFn(reformat(c, r));
  }),
  _Op('comments', 'T1', 'match', (m, r, n) {
    final c = canonical(m, fname: n);
    return c == null ? null : _fromFn(addComments(c, r));
  }),
  _Op('rename', 'T2', 'match', (m, r, n) {
    final c = canonical(m, fname: n);
    return c == null ? null : _fromFn(renameAll(c, r));
  }),
  _Op('wrap_helper', 'T3', 'match', (m, r, n) {
    final c = canonical(m, fname: n);
    if (c == null) return null;
    final rn = renameAll(c, r) ?? c;
    return _fromFn(wrapHelper(rn, r, 'local${_cap(n)}'));
  }),
  _Op('inline_site', 'T3', 'match', (m, r, n) {
    final c = canonical(m, fname: n);
    if (c == null) return null;
    final i = inlineSite(c, r, 'process${_cap(n)}');
    if (i == null) return null;
    return _Case(
      i.text,
      i.call,
      regionStart: i.startLine,
      regionEnd: i.endLine,
    );
  }),
  _Op('reorder_indep', 'T3', 'match', (m, r, n) {
    final c = canonical(m, fname: n);
    return c == null ? null : _fromFn(reorderIndependent(c, r));
  }),
  _Op('idiom_variant', 'T4', 'match', (m, r, n) {
    final c = canonical(m, fname: n);
    return c == null ? null : _fromFn(idiomVariant(c, r));
  }),
  _Op('combo', 'T3', 'match', (m, r, n) {
    var c = canonical(m, fname: n);
    if (c == null) return null;
    c = renameAll(c, r) ?? c;
    c = reformat(c, r) ?? c;
    c = addComments(c, r) ?? c;
    return _fromFn(wrapHelper(c, r, 'my${_cap(n)}'));
  }),
  _Op('literal_changed', 'T2', 'diverge', (m, r, n) {
    final c = canonical(m, fname: n);
    return c == null ? null : _fromFn(changeLiteral(c, r));
  }),
  _Op('guard_removed', 'T3', 'diverge', (m, r, n) {
    final c = canonical(m, fname: n);
    return c == null ? null : _fromFn(removeGuard(c, r));
  }),
];

// -------------------------------------------------------------- decoys

const _fieldNames = [('id', 'int'), ('label', 'String')];

_Case? _nameClash(LibMember m, Random rng, int k) {
  final def = defaultFor(m.ret);
  if (def == null && m.ret != 'void') return null;
  final cls = '${_cap([
    'Ticket',
    'Badge',
    'Token',
    'Crate',
    'Widget'
  ][rng.nextInt(5)])}$k';
  final params = <P>[for (final p in m.params) p.copy()];
  final plist = _paramList(params);
  final b = StringBuffer()
    ..writeln('class $cls {')
    ..writeln('  $cls(this.${_fieldNames[0].$1}, this.${_fieldNames[1].$1});')
    ..writeln('  final int id;')
    ..writeln('  final String label;');
  final tp = m.typeParams;
  final body = m.ret == 'void'
      ? "{\n    audit.add('\$label');\n  }"
      : '{\n    audit.add(\'\$label#\$id\');\n    return $def;\n  }';
  if (m.isGetter) {
    b.writeln('  final List<String> audit = <String>[];');
    b.writeln('  ${m.ret} get ${m.name} $body');
  } else {
    b.writeln('  final List<String> audit = <String>[];');
    b.writeln('  ${m.ret} ${m.name}$tp($plist) $body');
  }
  b.writeln('}');
  var code = b.toString();
  if (!m.isGetter &&
      m.params.every((p) => p.kind != 'req' && p.kind != 'reqnamed')) {
    code += '\nvoid use$cls($cls t) {\n  t.${m.name}();\n}\n';
  } else if (m.isGetter) {
    code += '\nvoid use$cls($cls t) {\n  t.${m.name};\n}\n';
  }
  return _Case(code, '');
}

String _paramList(List<P> ps) {
  final req = [
    for (final p in ps)
      if (p.kind == 'req') '${p.type} ${p.name}',
  ];
  final opt = [
    for (final p in ps)
      if (p.kind == 'opt')
        '${p.type} ${p.name}${p.def != null ? ' = ${p.def}' : ''}',
  ];
  final named = [
    for (final p in ps)
      if (p.kind == 'named')
        '${p.type} ${p.name}${p.def != null ? ' = ${p.def}' : ''}'
      else if (p.kind == 'reqnamed')
        'required ${p.type} ${p.name}',
  ];
  final parts = [...req];
  if (opt.isNotEmpty) parts.add('[${opt.join(', ')}]');
  if (named.isNotEmpty) parts.add('{${named.join(', ')}}');
  return parts.join(', ');
}

_Case? _flip2(LibMember m, Random rng, String n) {
  final c = canonical(m, fname: n);
  if (c == null) return null;
  var f = flipSemantics(c, rng, 2);
  if (f == null) {
    final one = flipSemantics(c, rng, 1);
    if (one != null) f = changeLiteral(one, rng);
  }
  if (f == null) return null;
  return _Case(f.text, '');
}

_Case? _partial(LibMember m, Random rng, String n) {
  final c = canonical(m, fname: n);
  if (c == null) return null;
  final fd = parseFn(c.text);
  final body = fd?.functionExpression.body;
  final def = defaultFor(m.ret);
  if (fd == null ||
      body is! BlockFunctionBody ||
      body.block.statements.length < 3) return null;
  final st = body.block.statements;
  final keep = max(1, st.length ~/ 2);
  final head = c.text.substring(0, body.offset);
  final kept = c.text.substring(st.first.offset, st[keep - 1].end);
  final String tail;
  if (m.ret == 'void') {
    tail = '';
  } else if (def != null) {
    tail = '\n  return $def;';
  } else {
    return null;
  }
  final code = '$head{\n  $kept$tail\n}\n';
  if (!parsesClean(code)) return null;
  return _Case(code, '');
}

List<String> _imports(String code) => [
      if (RegExp(r'\b(Random|Point|Rectangle)\b|\b(min|max|pow|sqrt)\(')
          .hasMatch(code))
        "import 'dart:math';",
      if (RegExp(
        r'\b(Uint8List|Int32List|ByteData|Uint16List|Float64List|Uint32List)\b',
      ).hasMatch(code))
        "import 'dart:typed_data';",
      if (RegExp(
        r'\b(LinkedHashSet|LinkedHashMap|Queue|SplayTreeMap|SplayTreeSet|ListQueue)\b',
      ).hasMatch(code))
        "import 'dart:collection';",
    ];

// ------------------------------------------------------------------ main

Future<void> main(List<String> argv) async {
  final p = ArgParser()
    ..addOption('out', mandatory: true)
    ..addOption('seed', defaultsTo: '1')
    ..addOption('lib', defaultsTo: '../../lib')
    ..addOption('members', defaultsTo: '150')
    ..addOption('per-op', defaultsTo: '16')
    ..addOption('decoys', defaultsTo: '100')
    ..addOption(
      'fn-style',
      defaultsTo: 'project',
      allowed: ['project', 'same'],
      help:
          'project: injected function is named my<Member> (a project helper); same: named exactly like the util '
          '(libmatch then rejects it as possible self recursion)',
    )
    ..addFlag(
      'verify',
      negatable: false,
      help: 'run dart analyze on the corpus and list failing members',
    )
    ..addFlag(
      'update-denylist',
      negatable: false,
      help: 'with --verify: append failing members to src/lib_denylist.txt',
    );
  final a = p.parse(argv);
  // Strict tryParse helper: bad flag value throws a clear ArgumentError.
  final seed = parseIntArg('seed', a['seed'] as String?);
  final libDir = Directory(a['lib'] as String)
      .absolute
      .path
      .replaceAll(RegExp(r'[\\/]\.?$'), '');
  final libResolved = Directory(libDir).resolveSymbolicLinksSync();
  final ex = Extractor(libResolved)..run();
  stdout.writeln(
    'extracted ${ex.members.length} pure-Dart public members from $libDir',
  );

  // keep only members that canonicalise
  final usable = <LibMember>[
    for (final m in ex.members)
      if (canonical(m) != null) m,
  ];
  stdout.writeln('usable (canonicalise cleanly): ${usable.length}');

  // spread across categories: round robin over shuffled per-category lists
  final byCat = <String, List<LibMember>>{};
  for (final m in usable) {
    byCat.putIfAbsent(m.category, () => []).add(m);
  }
  final cats = byCat.keys.toList()..sort();
  for (final c in cats) {
    byCat[c]!.shuffle(Random(seed * 7919 + _h(c) % 1000));
  }
  // priority categories first (they hold the most commonly duplicated code)
  const prio = [
    'string',
    'list',
    'map',
    'datetime',
    'num',
    'iterable',
    'int',
    'double',
    'json',
  ];
  cats.sort((x, y) {
    final ix = prio.indexOf(x), iy = prio.indexOf(y);
    if (ix >= 0 || iy >= 0)
      return (ix < 0 ? 99 : ix).compareTo(iy < 0 ? 99 : iy);
    return x.compareTo(y);
  });
  // Strict tryParse helper: bad flag value throws a clear ArgumentError.
  final want = parseIntArg('members', a['members'] as String?);
  final selected = <LibMember>[];
  final cursor = {for (final c in cats) c: 0};
  var progressed = true;
  while (selected.length < want && progressed) {
    progressed = false;
    for (final c in cats) {
      if (selected.length >= want) break;
      // priority categories get 3 picks per round, the long tail 1
      final take = prio.contains(c) ? 3 : 1;
      for (var t = 0;
          t < take && cursor[c]! < byCat[c]!.length && selected.length < want;
          t++) {
        selected.add(byCat[c]![cursor[c]!]);
        cursor[c] = cursor[c]! + 1;
        progressed = true;
      }
    }
  }
  final catCount = <String, int>{};
  for (final m in selected) {
    catCount[m.category] = (catCount[m.category] ?? 0) + 1;
  }
  stdout.writeln(
    'selected ${selected.length} members: ${catCount.entries.map((e) => '${e.key}=${e.value}').join(' ')}',
  );

  final out = Directory(a['out'] as String);
  if (out.existsSync()) out.deleteSync(recursive: true);
  Directory('${out.path}/corpus/lib').createSync(recursive: true);
  File('${out.path}/corpus/pubspec.yaml').writeAsStringSync(
    'name: libbench_project\npublish_to: none\nenvironment:\n  sdk: ">=3.5.0 <4.0.0"\n',
  );
  File('${out.path}/corpus/analysis_options.yaml').writeAsStringSync(
    'analyzer:\n  errors:\n    unused_element: ignore\n    unused_local_variable: ignore\n    unused_import: ignore\n',
  );

  final entries = <Map<String, dynamic>>[];
  // Strict tryParse helper: bad flag value throws a clear ArgumentError.
  final perOp = parseIntArg('per-op', a['per-op'] as String?);
  var caseNo = 0;

  // each file holds <= 8 cases from distinct members; one operator per file group
  void emitFiles(
    String dir,
    List<(LibMember, String, _Case, Map<String, dynamic>)> cases,
  ) {
    for (var i = 0; i < cases.length; i += 8) {
      final chunk = cases.sublist(i, min(i + 8, cases.length));
      final allCode = chunk.map((c) => c.$3.code).join('\n');
      final b = StringBuffer()
        ..writeln(
          '// Generated by bench/bin/inject_lib.dart (seed $seed). Project code; it does',
        )
        ..writeln(
          '// NOT import saropa_dart_utils. Each case re-implements one library member.',
        );
      var line = 3;
      for (final imp in _imports(allCode)) {
        b.writeln(imp);
        line++;
      }
      b.writeln();
      line++;
      final rel = 'lib/$dir/cases_${i ~/ 8 + 1}.dart';
      final usedNames = <String>{};
      for (final (_, _, c, meta) in chunk) {
        b.writeln('// ---- case ${meta['id']} ----');
        line++;
        final code = c.code;
        final startLine = line;
        b.write(code);
        line += '\n'.allMatches(code).length;
        b.writeln();
        line++;
        meta['file'] = rel;
        meta['startLine'] = startLine + c.regionStart;
        meta['endLine'] = startLine + c.regionEnd;
        meta['fnStartLine'] = startLine;
        meta['fnEndLine'] =
            startLine + '\n'.allMatches(code.trimRight()).length;
        entries.add(meta);
        usedNames.add(meta['id'] as String);
      }
      final f = File('${out.path}/corpus/$rel')..createSync(recursive: true);
      f.writeAsStringSync(b.toString());
    }
  }

  final projectNames = a['fn-style'] == 'project';
  String uniqueFn(LibMember m, Set<String> used, {bool decoy = false}) {
    final base = projectNames && !decoy ? 'my${_cap(m.name)}' : m.name;
    var n = base;
    var k = 2;
    while (used.contains(n)) {
      n = '$base$k';
      k++;
    }
    used.add(n);
    return n;
  }

  for (final op in _ops) {
    final order = [...selected]..shuffle(Random(seed * 31 + _h(op.name) % 997));
    final cases = <(LibMember, String, _Case, Map<String, dynamic>)>[];
    final used = <String>{};
    final r = Random(seed * 131 + _h(op.name) % 991);
    var tried = 0, na = 0;
    for (final m in order) {
      if (cases.length >= perOp) break;
      tried++;
      final fname = uniqueFn(m, used);
      final c = op.make(m, Random(r.nextInt(1 << 30)), fname);
      if (c == null) {
        used.remove(fname);
        na++;
        continue;
      }
      caseNo++;
      cases.add((
        m,
        op.name,
        c,
        {
          'id': 'L${caseNo.toString().padLeft(3, '0')}',
          'kind': 'dup',
          'operator': op.name,
          'type': op.type,
          'expect': op.expect,
          'member': {
            'id': m.id,
            'kind': m.kind,
            'container': m.container,
            'name': m.name,
            'getter': m.isGetter,
            'category': m.category,
            'onType': m.onType,
            'libFile': 'lib/${m.libRel}',
            'libLine': m.line,
          },
          'import': m.import,
          'expectedCall': c.call,
        },
      ));
    }
    stdout.writeln(
      '${op.name.padRight(16)} ${cases.length} cases (${na}/${tried} members not applicable)',
    );
    emitFiles(op.name, cases);
  }

  // ---- decoys
  // Strict tryParse helper: bad flag value throws a clear ArgumentError.
  final decoyTarget = parseIntArg('decoys', a['decoys'] as String?);
  final pool = [...usable]..shuffle(Random(seed * 977));
  // prefer members from the selected set, then the rest
  final decoyPool = [
    ...selected.reversed,
    ...pool.where((m) => !selected.contains(m)),
  ];
  final kinds = ['name_clash', 'flip2', 'partial'];
  final decoyCases = <(LibMember, String, _Case, Map<String, dynamic>)>[];
  final dr = Random(seed * 4243);
  final usedD = <String>{};
  var di = 0, idx = 0;
  final quota = {
    'name_clash': (decoyTarget * 0.4).round(),
    'flip2': (decoyTarget * 0.4).round(),
    'partial': 0,
  };
  quota['partial'] = decoyTarget - quota['name_clash']! - quota['flip2']!;
  final got = {for (final k in kinds) k: 0};
  while (decoyCases.length < decoyTarget && idx < decoyPool.length * 3) {
    final m = decoyPool[idx % decoyPool.length];
    final lap = idx ~/ decoyPool.length;
    idx++;
    // choose the kind with the largest remaining quota that has not been exhausted for this lap
    final order = [...kinds]
      ..sort((x, y) => (quota[y]! - got[y]!).compareTo(quota[x]! - got[x]!));
    for (final k in order) {
      if (got[k]! >= quota[k]!) continue;
      if (k == 'partial' && lap > 0) continue;
      final fname = uniqueFn(m, usedD);
      final r = Random(dr.nextInt(1 << 30));
      final _Case? c = switch (k) {
        'name_clash' => _nameClash(m, r, ++di),
        'flip2' => _flip2(m, r, fname),
        _ => _partial(m, r, fname),
      };
      if (c == null) {
        usedD.remove(fname);
        continue;
      }
      caseNo++;
      got[k] = got[k]! + 1;
      decoyCases.add((
        m,
        k,
        c,
        {
          'id': 'D${caseNo.toString().padLeft(3, '0')}',
          'kind': 'decoy',
          'operator': 'decoy_$k',
          'type': '-',
          'expect': 'none',
          'member': {
            'id': m.id,
            'kind': m.kind,
            'container': m.container,
            'name': m.name,
            'getter': m.isGetter,
            'category': m.category,
            'onType': m.onType,
            'libFile': 'lib/${m.libRel}',
            'libLine': m.line,
          },
          'import': m.import,
          'expectedCall': '',
        },
      ));
      break;
    }
  }
  stdout.writeln(
    'decoys: ${decoyCases.length} ${got.entries.map((e) => '${e.key}=${e.value}').join(' ')}',
  );
  // decoys go in one file group per kind so the file path says what they are
  for (final k in kinds) {
    emitFiles('decoy_$k', [
      for (final c in decoyCases)
        if (c.$2 == k) c,
    ]);
  }

  entries.sort((x, y) => (x['id'] as String).compareTo(y['id'] as String));
  File('${out.path}/truth.json').writeAsStringSync(
    const JsonEncoder.withIndent(' ').convert({
      'version': 1,
      'seed': seed,
      'libDir': libDir,
      'entries': entries,
    }),
  );
  File('${out.path}/members.json').writeAsStringSync(
    const JsonEncoder.withIndent(' ').convert([
      for (final m in selected)
        {'id': m.id, 'ret': m.ret, 'category': m.category, 'kind': m.kind},
    ]),
  );
  final dups = entries.where((e) => e['kind'] == 'dup').length;
  stdout.writeln(
    'wrote ${entries.length} entries ($dups duplicates, ${entries.length - dups} decoys) to ${out.path}',
  );
  if (a['verify'] as bool) {
    final r = await Process.run('dart', [
      'analyze',
      '--format=machine',
      '${out.path}/corpus',
    ]);
    final bad = <String>{};
    var nErr = 0;
    for (final l in '${r.stdout}\n${r.stderr}'.split('\n')) {
      final f = l.split('|');
      if (f.length < 8 || f[0] != 'ERROR') continue;
      nErr++;
      final file = f[3].replaceAll('\\', '/');
      final ln = int.tryParse(f[4]) ?? 0;
      for (final e in entries) {
        if (file.endsWith('/corpus/${e['file']}') &&
            ln >= (e['fnStartLine'] as int) - 1 &&
            ln <= (e['fnEndLine'] as int)) {
          bad.add('${(e['member'] as Map)['id']}');
        }
      }
    }
    stdout.writeln('verify: $nErr analyzer errors in ${bad.length} members');
    for (final b in bad) {
      stdout.writeln('  $b');
    }
    if (a['update-denylist'] as bool && bad.isNotEmpty) {
      final f = File(
        Platform.script.resolve('../src/lib_denylist.txt').toFilePath(),
      );
      f.writeAsStringSync('${bad.join('\n')}\n', mode: FileMode.append);
    }
    if (nErr > 0) exitCode = 1;
  }
}
