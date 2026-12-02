/// Builds the clone-injection benchmark corpus.
///
///   dart run bench/bin/inject.dart --out /tmp/bench1 --seed 1 --per-op 12
///   (optionally --roots name=dir,name=dir)
///
/// Layout of --out:
///   baseline/REPO/...  untouched copy of the source roots
///   corpus/REPO/...    same files, with mutated chunks appended
///   truth.json            ground truth (one entry per injection / decoy)
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:args/args.dart';

import '../src/cli_args.dart';
import '../src/mutators.dart';

class Candidate {
  Candidate(
    this.file,
    this.source,
    this.name,
    this.isMethod,
    this.start,
    this.end,
    this.nameOff,
    this.nameEnd,
    this.stmtRanges,
    this.openBrace,
  );
  final String file; // corpus-relative
  final String source;
  final String name;
  final bool isMethod;
  final int start, end, nameOff, nameEnd, openBrace;
  final List<(int, int)> stmtRanges;
  bool used = false;

  int lineOf(int off) => '\n'.allMatches(source.substring(0, off)).length + 1;
}

class _Finder extends RecursiveAstVisitor<void> {
  _Finder(this.file, this.source, this.out);
  final String file, source;
  final List<Candidate> out;

  void _consider(
    AstNode n,
    Token nameTok,
    FunctionBody body,
    bool isMethod,
    int start,
  ) {
    if (body is! BlockFunctionBody || body.isGenerator) return;
    final st = body.block.statements;
    if (st.length < 10) return;
    final len = n.end - start;
    if (len < 250 || len > 5000) return;
    if (nameTok.lexeme == 'operator' || nameTok.lexeme.startsWith('operator')) {
      return;
    }
    out.add(
      Candidate(
        file,
        source,
        nameTok.lexeme,
        isMethod,
        start,
        n.end,
        nameTok.offset,
        nameTok.end,
        [for (final s in st) (s.offset, s.end)],
        body.block.leftBracket.offset,
      ),
    );
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration n) {
    if (n.parent is CompilationUnit && !n.isGetter && !n.isSetter) {
      _consider(
        n,
        n.name,
        n.functionExpression.body,
        false,
        n.firstTokenAfterCommentAndMetadata.offset,
      );
    }
    super.visitFunctionDeclaration(n);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration n) {
    if (!n.isOperator && !n.isGetter && !n.isSetter) {
      _consider(
        n,
        n.name,
        n.body,
        true,
        n.firstTokenAfterCommentAndMetadata.offset,
      );
    }
    super.visitMethodDeclaration(n);
  }
}

String _rel(String root, String path) => path
    .substring(root.length)
    .replaceAll(r'\', '/')
    .replaceFirst(RegExp('^/'), '');

int _lines(String s) => '\n'.allMatches(s).length;

Future<void> main(List<String> argv) async {
  final p = ArgParser()
    ..addOption('out', mandatory: true)
    ..addOption('seed', defaultsTo: '1')
    ..addOption('per-op', defaultsTo: '12', help: 'injections per operator')
    ..addOption('decoys', defaultsTo: '30')
    ..addOption(
      'block-fraction',
      defaultsTo: '0.5',
      help: 'share of injections that copy a statement run, not a function',
    )
    ..addOption(
      'roots',
      defaultsTo:
          'saropa_lints=/home/user/saropa/saropa_lints/lib,'
          'drift=/home/user/saropa/saropa_drift_advisor/lib,'
          'utils=/home/user/saropa_dart_utils/lib',
    );
  final a = p.parse(argv);
  final out = Directory(a['out'] as String);
  // Strict tryParse helpers: bad flag values throw a clear ArgumentError.
  final seed = parseIntArg('seed', a['seed'] as String?);
  final perOp = parseIntArg('per-op', a['per-op'] as String?);
  final nDecoys = parseIntArg('decoys', a['decoys'] as String?);
  final blockFrac = parseDoubleArg(
    'block-fraction',
    a['block-fraction'] as String?,
  );
  final rng = Random(seed);

  if (out.existsSync()) out.deleteSync(recursive: true);
  final files = <String, String>{}; // corpus-relative -> source
  for (final spec in (a['roots'] as String).split(',')) {
    final kv = spec.split('=');
    final root = Directory(kv[1]).absolute.path;
    final list =
        Directory(root)
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .where(
              (f) =>
                  f.path.endsWith('.dart') &&
                  !f.path.endsWith('.g.dart') &&
                  !f.path.endsWith('.freezed.dart'),
            )
            .toList()
          ..sort((x, y) => x.path.compareTo(y.path));
    for (final f in list) {
      files['${kv[0]}/${_rel(root, f.path)}'] = f.readAsStringSync();
    }
  }
  final paths = files.keys.toList()..sort();

  final cands = <Candidate>[];
  for (final f in paths) {
    final r = parseString(
      content: files[f]!,
      throwIfDiagnostics: false,
      featureSet: FeatureSet.latestLanguageVersion(),
    );
    if (r.errors.isNotEmpty) continue;
    r.unit.accept(_Finder(f, files[f]!, cands));
  }
  stderr.writeln('files=${paths.length} candidates=${cands.length}');
  cands.shuffle(rng);

  // Appended text per target file.
  final appended = <String, StringBuffer>{};
  int curLines(String f) {
    final b = appended[f];
    return _lines(files[f]!) + (b == null ? 0 : _lines(b.toString()));
  }

  final truth = <Map<String, dynamic>>[];
  var uid = 0;

  String targetFor(String srcFile) {
    while (true) {
      final t = paths[rng.nextInt(paths.length)];
      if (t != srcFile) return t;
    }
  }

  void place(
    Map<String, dynamic> meta,
    String wrapOpen,
    Unit u,
    String wrapClose,
    String target,
  ) {
    final b = appended.putIfAbsent(target, () => StringBuffer());
    var base = files[target]!;
    if (!base.endsWith('\n')) {
      b.write('\n');
      base += '\n';
    }
    final before = curLines(target) + (files[target]!.endsWith('\n') ? 0 : 1);
    // One blank separator line, then the wrapper and the unit.
    final startLine = before + 2 + _lines(wrapOpen);
    final text = u.text;
    b.write('\n$wrapOpen$text$wrapClose\n');
    meta['targetFile'] = target;
    meta['targetStart'] = startLine;
    meta['targetEnd'] = startLine + _lines(text);
    truth.add(meta);
  }

  // ----- clone injections
  for (final op in operators) {
    var made = 0;
    var tries = 0;
    for (final c in cands) {
      if (made >= perOp) break;
      if (c.used) continue;
      tries++;
      final id = 'inj${(uid++).toString().padLeft(4, '0')}';
      final block = rng.nextDouble() < blockFrac;
      Unit unit;
      int srcStart, srcEnd;
      final src = c.source;
      if (block) {
        final n = c.stmtRanges.length;
        const run = 10;
        if (n < run) {
          uid--;
          continue;
        }
        final s0 = rng.nextInt(n - run + 1);
        final a0 = c.stmtRanges[s0].$1, b0 = c.stmtRanges[s0 + run - 1].$2;
        unit = Unit('void _${id}Blk() {', src.substring(a0, b0), '}');
        srcStart = c.lineOf(a0);
        srcEnd = c.lineOf(b0);
      } else {
        final hdr = src.substring(c.start, c.openBrace + 1);
        final newName = '${c.name}Inj$id';
        final h =
            hdr.substring(0, c.nameOff - c.start) +
            newName +
            hdr.substring(c.nameEnd - c.start);
        final bodyStart = c.openBrace + 1;
        final bodyEnd = c.end - 1;
        unit = Unit(h, src.substring(bodyStart, bodyEnd).trim(), '}');
        srcStart = c.lineOf(c.start);
        srcEnd = c.lineOf(c.end);
      }
      if (!parsesClean(unit.text)) {
        uid--;
        continue;
      }
      final m = op.apply(unit, rng);
      if (m == null || !parsesClean(m.text)) {
        uid--;
        continue;
      }
      c.used = true;
      final target = targetFor(c.file);
      final wrapOpen = (!block && c.isMethod) ? 'class _Inj$id {\n' : '';
      final wrapClose = (!block && c.isMethod) ? '\n}' : '';
      place(
        {
          'id': id,
          'operator': op.name,
          'expected': op.expected,
          'granularity': block ? 'block' : 'function',
          'sourceFile': c.file,
          'sourceStart': srcStart,
          'sourceEnd': srcEnd,
          'decoy': false,
        },
        wrapOpen,
        m,
        wrapClose,
        target,
      );
      made++;
    }
    stderr.writeln('${op.name}: $made/$perOp (tried $tries)');
  }

  // ----- decoys: 10 statements, each from a different random function
  final pool = <String>[];
  for (final c in cands) {
    for (final r in c.stmtRanges) {
      final s = c.source.substring(r.$1, r.$2);
      if (s.length >= 40 && s.length < 220 && !s.contains('\n')) pool.add(s);
    }
  }
  for (var d = 0; d < nDecoys; d++) {
    final id = 'dec${d.toString().padLeft(4, '0')}';
    final stmts = [for (var i = 0; i < 10; i++) pool[rng.nextInt(pool.length)]];
    final u = Unit('void _${id}Decoy() {', stmts.join('\n'), '}');
    if (!parsesClean(u.text)) continue;
    final target = paths[rng.nextInt(paths.length)];
    place(
      {
        'id': id,
        'operator': 'decoy_mixed_statements',
        'expected': 'NONE',
        'granularity': 'block',
        'sourceFile': '',
        'sourceStart': 0,
        'sourceEnd': 0,
        'decoy': true,
      },
      '',
      u,
      '',
      target,
    );
  }

  // ----- write
  for (final e in files.entries) {
    File('${out.path}/baseline/${e.key}')
      ..createSync(recursive: true)
      ..writeAsStringSync(e.value);
    File('${out.path}/corpus/${e.key}')
      ..createSync(recursive: true)
      ..writeAsStringSync('${e.value}${appended[e.key] ?? ''}');
  }
  File('${out.path}/truth.json').writeAsStringSync(
    const JsonEncoder.withIndent(' ').convert(<String, dynamic>{
      'seed': seed,
      'perOp': perOp,
      'entries': truth,
    }),
  );
  stderr.writeln('wrote ${truth.length} entries to ${out.path}');
}
