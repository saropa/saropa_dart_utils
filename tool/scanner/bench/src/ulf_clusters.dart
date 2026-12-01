/// ULF-based clone detector glue for the injection benchmark: converts
/// `UlfIndex.dupes` groups into `CloneCluster`s so `score.dart` scores them
/// exactly like the classic detector.
library;

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/clones/clones.dart';
import 'package:saropa_scan/src/ulf/ulf_corpus.dart';
import 'package:saropa_scan/src/ulf/ulf_index.dart';
import 'package:saropa_scan/src/ulf/ulf_options.dart';

BlockKind _kindOf(String kindName) {
  if (kindName == 'SEQ' || kindName == 'Block') return BlockKind.statements;
  if (kindName.endsWith('Declaration') && kindName != 'VariableDeclaration')
    return BlockKind.function;
  return BlockKind.expression;
}

/// Clusters of [root] from ULF level [level] (1 = alpha-equal, 2 = + literals abstracted).
List<CloneCluster> ulfClusters(
  String root, {
  int level = 1,
  int minTokens = 20,
  int window = 10,
}) {
  final corpus = UlfCorpus(UlfOptions(window: window))..addRoot(root);
  final ix = UlfIndex(corpus);
  final t = corpus.table;
  final out = <CloneCluster>[];
  var n = 0;
  for (final g in ix.dupes(level, minTokens: minTokens)) {
    final blocks = <CloneBlock>[];
    for (final o in g.occ) {
      final f = corpus.files[t.file[o]];
      final rel = p.relative(f.path, from: root).replaceAll(r'\', '/');
      final sl = f.lineOf(t.start[o]);
      final el = f.lineOf(t.end[o]);
      blocks.add(
        CloneBlock(
          file: rel,
          kind: _kindOf(corpus.hasher.kindName(t.kind[o])),
          tokStart: 0,
          tokEnd: t.tokens[o],
          offset: t.start[o],
          end: t.end[o],
          range: CodeRange(sl, 1, el, 1),
          statementCount: 0,
          blockId: -1,
          windowStart: -1,
        ),
      );
    }
    out.add(
      CloneCluster(
        id: 'ulf-${++n}',
        blocks: blocks,
        nearMiss: false,
        similarity: 1.0,
      ),
    );
  }
  return out;
}
