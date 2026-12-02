// CLI-less probe: `dart run tool/inline_probe.dart <project> <libdir> [--depth=2]
// [--budget=800] [--min-tokens=12] [--compose] [--examples=10]`.
// Prints counts for the call-expanded hash level (see
// plans/scanner/unified/06_inlining_outlining_composition.md).
import 'dart:io';

import 'package:saropa_scan/src/inline/inline.dart';

import '../bench/src/cli_args.dart';

FnIndex _load(String label, String dir) {
  final ix = FnIndex(label);
  final root = Directory(dir);
  for (final f
      in root.listSync(recursive: true, followLinks: false).whereType<File>()) {
    final p = f.path;
    if (!p.endsWith('.dart') ||
        p.endsWith('.g.dart') ||
        p.endsWith('.freezed.dart'))
      continue;
    try {
      ix.addSource(p.substring(root.path.length), f.readAsStringSync());
    } on FileSystemException {
      continue;
    }
  }
  ix.finish();
  return ix;
}

String _short(String id) => id.split('#').last;

void main(List<String> args) {
  final pos = args.where((a) => !a.startsWith('--')).toList();
  if (pos.length < 2) {
    stderr.writeln(
      'usage: dart run tool/inline_probe.dart <project> <libdir> [--depth=N] [--budget=N] [--min-tokens=N] [--compose] [--examples=N]',
    );
    exit(64);
  }
  int opt(String k, int d) {
    for (final a in args) {
      // Strict tryParse via shared helper: a malformed value fails with a
      // clear message naming the flag rather than a raw FormatException.
      if (a.startsWith('--$k=')) {
        return parseIntArg(k, a.substring(k.length + 3));
      }
    }
    return d;
  }

  final depth = opt('depth', 2);
  final budget = opt('budget', 800);
  final minTok = opt('min-tokens', 12);
  final examples = opt('examples', 10);
  final compose = args.contains('--compose');
  final sw = Stopwatch()..start();
  final proj = _load('project', pos[0]);
  final lib = _load('lib', pos[1]);
  stdout.writeln(
    'project: ${proj.filesParsed} files, ${proj.fns.length} fns; lib: ${lib.filesParsed} files, ${lib.fns.length} fns (${sw.elapsedMilliseconds} ms)',
  );

  // Single-caller private helpers in the project.
  final callers = proj.callersMap();
  final singles = <FnDef>[
    for (final f in proj.fns)
      if (f.isPrivate &&
          (callers[f.id]?.length ?? 0) == 1 &&
          !proj.recursive.contains(f.id) &&
          f.unsupported == null)
        f,
  ];
  final privates = proj.fns.where((f) => f.isPrivate).length;
  stdout.writeln(
    'project private fns: $privates; single-caller private helpers: ${singles.length}; recursive fns: ${proj.recursive.length}',
  );

  // Library members built from other library members.
  final lex = Expander(lib, maxDepth: depth, budgetTokens: budget);
  final composites = <FnDef>[];
  for (final f in lib.fns) {
    if (f.unsupported == null && lex.expand(f, 1).inlined.isNotEmpty)
      composites.add(f);
  }
  stdout.writeln(
    'library members with >=1 inlinable library callee: ${composites.length}/${lib.fns.length}',
  );
  for (final f in composites.take(examples)) {
    stdout.writeln(
      '  ${_short(f.id)} <= ${lex.expand(f, 1).inlined.map(_short).toSet().join(', ')}',
    );
  }

  final m = InlineMatcher(
    proj,
    lib,
    maxDepth: depth,
    budgetTokens: budget,
    minTokens: minTok,
  );
  final all = m.matchAll(includeDirect: true);
  final by = <InlineCase, int>{};
  for (final x in all) {
    by[x.kind] = (by[x.kind] ?? 0) + 1;
  }
  stdout.writeln(
    'matches (min $minTok tokens): direct=${by[InlineCase.direct] ?? 0} '
    'only-after-lib-inlining=${by[InlineCase.libraryInlined] ?? 0} '
    'only-after-project-inlining=${by[InlineCase.projectInlined] ?? 0} '
    'only-after-both=${by[InlineCase.both] ?? 0}',
  );
  final singleIds = singles.map((f) => f.id).toSet();
  final viaSingle = all
      .where(
        (x) =>
            x.kind != InlineCase.direct &&
            x.projectLevel.inlined.any(singleIds.contains),
      )
      .length;
  stdout.writeln(
    'extra matches that inlined a single-caller private helper: $viaSingle',
  );
  var shown = 0;
  for (final x in all.where((x) => x.kind != InlineCase.direct)) {
    if (shown++ >= examples) break;
    stdout.writeln(
      '  [${x.kind.name}] ${_short(x.project.id)} == ${_short(x.lib.id)}: ${x.evidence}${x.caveats.isEmpty ? '' : ' (caveats: ${x.caveats.length})'}',
    );
  }

  if (compose) {
    final cf = CompositionFinder(m);
    var subs = 0, comps = 0, chained = 0;
    final out = <Composition>[];
    for (final f in proj.fns) {
      Composition? best;
      for (final lv in <int>[0, if (depth > 0) 1]) {
        final c = cf.find(f, level: lv);
        if (c != null && (best == null || c.score > best.score)) best = c;
      }
      if (best == null) continue;
      if (best.isComposition) {
        comps++;
        if (best.chained) chained++;
      } else {
        subs++;
      }
      out.add(best);
    }
    stdout.writeln(
      'sub-method matches=$subs compositions=$comps (chained=$chained)',
    );
    out.sort((a, b) => b.score.compareTo(a.score));
    for (final c in out.take(examples)) {
      stdout.writeln(
        '  ${_short(c.project.id)} score=${c.score.toStringAsFixed(2)} cov=${c.coverage.toStringAsFixed(2)} => ${c.proposal}',
      );
    }
  }
  stdout.writeln('done in ${sw.elapsedMilliseconds} ms');
}
