/// Converts clusters into contract Findings (plain JSON maps).
library;

import 'au/cluster_adapter.dart';
import 'au/proposal_types.dart';
import 'block_extractor.dart';
import 'clone_models.dart';

Map<String, dynamic> _loc(CloneBlock b) => <String, dynamic>{
      'file': b.file,
      'range': b.range.toJson(),
    };

String _snippet(FileUnit f, CloneBlock b) {
  final s = f.source.substring(b.offset, b.end);
  return s.length <= 400 ? s : '${s.substring(0, 400)}...';
}

/// Hole table in a compact form: id, kind, parameter group and the value each
/// occurrence uses (absent optional gaps are `null`).
List<Map<String, dynamic>> _holeTable(FunctionProposal p) => [
      for (final h in p.holes)
        <String, dynamic>{
          'id': h.id,
          'kind': h.kind.name,
          'group': h.group,
          'slot': h.slot,
          'values': [
            for (final b in h.bindings) b.present ? b.text.trim() : null
          ],
        },
    ];

/// The `cluster.suggestion` JSON. The legacy fields (`name`, `signature`,
/// `body`, `parameters`, `extensionForm`, `note`) are unchanged; the richer
/// AU result is added alongside: `tier`, `score`, `refusals`, `holes`,
/// `proposal` (params with role/default/named, generics, call sites, cost).
Map<String, dynamic>? _suggestionJson(
  UtilSuggestion? sug,
  FunctionProposal? p,
) {
  if (sug == null && (p == null || p.isRefused)) return null;
  final base = (sug ?? proposalToSuggestion(p!)).toJson();
  if (p == null) return base;
  return <String, dynamic>{
    ...base,
    'tier': p.tier.name,
    if (p.cost != null) 'score': p.cost!.score,
    'refusals': [for (final r in p.refusals) r.toJson()],
    'holes': _holeTable(p),
    'proposal': p.toJson()..remove('holes'),
  };
}

/// Blocks of the clusters [c] explains, minus the ones inside [self] (they are
/// not "related", they are part of this very finding) and duplicates.
List<CloneBlock> _nested(CloneCluster c, CloneBlock self) {
  final seen = <String>{};
  return <CloneBlock>[
    for (final o in c.childBlocks)
      if (!(o.file == self.file &&
              o.offset >= self.offset &&
              o.end <= self.end) &&
          seen.add('${o.file}:${o.offset}:${o.end}'))
        o,
  ];
}

List<Map<String, dynamic>> buildFindings(
  List<CloneCluster> clusters,
  Map<String, FileUnit> files, {
  int relatedLimit = 10,
}) {
  final out = <Map<String, dynamic>>[];
  final cache = AuParseCache();
  for (final c in clusters) {
    final sug = c.suggestion;
    FunctionProposal? proposal;
    try {
      proposal = proposeForCluster(c, files, cache: cache);
    } catch (_) {
      proposal = null; // the enrichment must never break reporting
    }
    final sugJson = _suggestionJson(sug, proposal);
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
      ..write(
        '${c.nearMiss ? 'Near-duplicate' : 'Duplicate'} $what '
        'repeated ${c.occurrences}x across $files_ file(s)',
      );
    if (sug != null) {
      msg.write('; consider extracting `${sug.name}`');
      if (sug.parameters.isNotEmpty) {
        msg.write(
          ' (params: '
          '${sug.parameters.map((p) => '${p.type} ${p.name}').join(', ')})',
        );
      }
    }
    for (var bi = 0; bi < c.blocks.length; bi++) {
      final b = c.blocks[bi];
      final site = proposal != null && !proposal.isRefused
          ? proposal.callSites.where((s) => s.occurrence == bi).firstOrNull
          : null;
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
        // Sibling members first, then the blocks of the explained (nested)
        // clusters this one subsumes.
        'related': [
          for (final o
              in c.blocks.where((o) => !identical(o, b)).take(relatedLimit))
            _loc(o),
          for (final o in _nested(c, b).take(relatedLimit)) _loc(o),
        ],
        'confidence': c.nearMiss ? c.similarity : 1.0,
        'cluster': <String, dynamic>{
          'id': c.id,
          'stableId': c.stableId,
          'independent': c.independent,
          'similarityLabel': c.similarityLabel,
          if (c.children.isNotEmpty)
            'nested': [for (final k in c.children) k.id],
          'occurrences': c.occurrences,
          'files': files_,
          'score': c.score,
          'blockKind': c.blocks.first.kind.name,
          'similarity': c.similarity,
          if (sugJson != null) 'suggestion': sugJson,
          if (site != null) 'callSite': site.text,
        },
      });
    }
  }
  return out;
}
