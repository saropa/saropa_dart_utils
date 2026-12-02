/// Bridges token-level [CloneCluster]s to the AST anti-unifier: parses each
/// occurrence (statement runs and expressions are wrapped so analyzer can parse
/// them) and supplies context (library, enclosing type, text after the region).
library;

import 'dart:math' as math;

import 'package:analyzer/dart/ast/ast.dart';

import '../block_extractor.dart';
import '../clone_models.dart';
import 'proposal_types.dart';
import 'proposer.dart';
import 'source.dart';

/// Caches whole-file parses (for enclosing-type / after-region context).
class AuParseCache {
  final Map<String, CompilationUnit?> _units = <String, CompilationUnit?>{};

  CompilationUnit? unitOf(FileUnit f) => _units.putIfAbsent(f.path, () {
        try {
          return parseAu(f.source, path: f.path);
        } catch (_) {
          return null;
        }
      });
}

/// One occurrence prepared for unification.
class AuOccurrence {
  AuOccurrence(this.node, this.baseOffset);
  final AstNode node;

  /// Added to node offsets to obtain file offsets.
  final int baseOffset;
}

/// Parses [b] (from [f]) into an AST node; null when it cannot be parsed.
AuOccurrence? parseOccurrence(FileUnit f, CloneBlock b) {
  final slice = f.source.substring(b.offset, b.end);
  try {
    switch (b.kind) {
      case BlockKind.function:
        final u = parseAu(slice);
        if (u.declarations.isNotEmpty &&
            u.declarations.first is FunctionDeclaration) {
          return AuOccurrence(u.declarations.first, b.offset);
        }
        const pre = 'class __C {\n';
        final w = parseAu('$pre$slice\n}');
        final cls = w.declarations.first;
        if (cls is ClassDeclaration && cls.members.isNotEmpty) {
          return AuOccurrence(cls.members.first, b.offset - pre.length);
        }
        return null;
      case BlockKind.expression:
        const pre = 'dynamic __au() => ';
        final w = parseAu('$pre$slice;');
        final fd = w.declarations.first;
        if (fd is FunctionDeclaration) {
          final body = fd.functionExpression.body;
          if (body is ExpressionFunctionBody) {
            return AuOccurrence(body.expression, b.offset - pre.length);
          }
        }
        return null;
      case BlockKind.statements:
        const pre = 'void __au() {\n';
        final w = parseAu('$pre$slice\n}');
        final fd = w.declarations.first;
        if (fd is FunctionDeclaration) {
          final body = fd.functionExpression.body;
          if (body is BlockFunctionBody) {
            return AuOccurrence(body.block, b.offset - pre.length);
          }
        }
        return null;
    }
  } catch (_) {
    return null;
  }
}

/// Proposes a shared function for [cluster]; null when an occurrence cannot be
/// parsed. Never throws.
FunctionProposal? proposeForCluster(
  CloneCluster cluster,
  Map<String, FileUnit> files, {
  ProposalOptions options = const ProposalOptions(),
  AuParseCache? cache,
  int maxOccurrences = 8,
}) {
  try {
    final cch = cache ?? AuParseCache();
    final blocks = cluster.blocks.take(maxOccurrences).toList();
    final occ = <AuOccurrence>[];
    final libs = <String>[];
    final types = <String?>[];
    final after = <String>[];
    for (final b in blocks) {
      final f = files[b.file];
      if (f == null) return null;
      final o = parseOccurrence(f, b);
      if (o == null) return null;
      occ.add(o);
      libs.add(b.file);
      String? type;
      var afterText = '';
      final whole = cch.unitOf(f);
      if (whole != null) {
        for (final d in whole.declarations) {
          if (d.offset <= b.offset && b.end <= d.end) {
            if (d is ClassDeclaration) {
              type = d.name.lexeme;
              for (final m in d.members) {
                if (m.offset <= b.offset && b.end <= m.end) {
                  afterText = f.source.substring(b.end, m.end);
                }
              }
            } else {
              afterText = f.source.substring(b.end, d.end);
            }
          }
        }
      }
      types.add(type);
      after.add(afterText);
    }
    return proposeFunction(
      [for (final o in occ) o.node],
      options: options,
      context: ProposalContext(
        libraries: libs,
        enclosingTypes: types,
        afterText:
            cluster.blocks.first.kind == BlockKind.function ? null : after,
        baseOffsets: [for (final o in occ) o.baseOffset],
        similarity: math.min(1.0, cluster.similarity),
      ),
    );
  } catch (_) {
    return null;
  }
}

/// Converts a proposal to the legacy [UtilSuggestion] shape.
UtilSuggestion proposalToSuggestion(FunctionProposal p) => UtilSuggestion(
      name: p.name,
      signature: p.signature,
      body: p.body,
      parameters: [
        for (final s in p.params)
          CloneParameter(
            name: s.name,
            type: s.type,
            values: [for (final a in s.args) a ?? (s.defaultValue ?? '')],
          ),
      ],
      extensionForm: p.extensionForm,
      note: [
        if (p.isRefused)
          'Not extractable: ${p.refusals.map((r) => r.code.name).join(', ')}.',
        ...p.notes,
      ].join(' '),
    );
