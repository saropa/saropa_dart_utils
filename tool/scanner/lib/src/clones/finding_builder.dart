/// Converts clusters into contract Findings (plain JSON maps).
library;

import 'block_extractor.dart';
import 'clone_models.dart';

Map<String, dynamic> _loc(CloneBlock b) =>
    <String, dynamic>{'file': b.file, 'range': b.range.toJson()};

String _snippet(FileUnit f, CloneBlock b) {
  final s = f.source.substring(b.offset, b.end);
  return s.length <= 400 ? s : '${s.substring(0, 400)}...';
}

List<Map<String, dynamic>> buildFindings(
    List<CloneCluster> clusters, Map<String, FileUnit> files,
    {int relatedLimit = 10}) {
  final out = <Map<String, dynamic>>[];
  for (final c in clusters) {
    final sug = c.suggestion;
    final kind = c.nearMiss ? 'near-duplicate' : 'duplicate';
    final ruleId = c.nearMiss ? 'clone.near-duplicate' : 'clone.duplicate';
    final hash = c.blocks.first.structHash.substring(0, 16);
    final files_ = c.distinctFiles;
    final what = switch (c.blocks.first.kind) {
      BlockKind.function => 'function',
      BlockKind.statements => 'statement block',
      BlockKind.expression => 'expression',
    };
    final msg = StringBuffer()
      ..write('${c.nearMiss ? 'Near-duplicate' : 'Duplicate'} $what '
          'repeated ${c.occurrences}x across $files_ file(s)');
    if (sug != null) {
      msg.write('; consider extracting `${sug.name}`');
      if (sug.parameters.isNotEmpty) {
        msg.write(' (params: '
            '${sug.parameters.map((p) => '${p.type} ${p.name}').join(', ')})');
      }
    }
    for (final b in c.blocks) {
      out.add(<String, dynamic>{
        'kind': kind,
        'ruleId': ruleId,
        'file': b.file,
        'range': b.range.toJson(),
        'severity': c.occurrences >= 5 ? 'warning' : 'info',
        'message': msg.toString(),
        'snippet': _snippet(files[b.file]!, b),
        'hash': hash,
        // Capped: a full list would be O(n^2) output for big clusters.
        'related': [
          for (final o
              in c.blocks.where((o) => !identical(o, b)).take(relatedLimit))
            _loc(o)
        ],
        'confidence': c.nearMiss ? c.similarity : 1.0,
        'cluster': <String, dynamic>{
          'id': c.id,
          'occurrences': c.occurrences,
          'files': files_,
          'score': c.score,
          'blockKind': c.blocks.first.kind.name,
          'similarity': c.similarity,
          if (sug != null) 'suggestion': sug.toJson(),
        },
      });
    }
  }
  return out;
}
