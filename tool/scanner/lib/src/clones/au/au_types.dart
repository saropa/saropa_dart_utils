/// Data model of the AST anti-unifier: options, template, holes, bindings.
library;

import 'package:analyzer/dart/ast/ast.dart';

import 'source.dart';

/// What a hole stands for (Section 2 / 3 of plans/scanner/dupes/02_variability).
enum HoleKind {
  /// Differing literal (`int/double/String/bool/null`).
  literal,

  /// Differing variable / property / method name (possibly a dotted chain).
  identifier,

  /// Differing type annotation.
  type,

  /// Any other differing expression subtree.
  expression,

  /// Differing binary operator (operands identical).
  operator,

  /// Differing statement (run) present in every occurrence.
  statementList,

  /// Differing function literal.
  callback,

  /// Statement run present in some occurrences and absent in others.
  optionalGap,
}

/// Which occurrence becomes the template's pivot.
enum AuPivot { first, medoidByLength }

/// Where a statement-run hole sits in the region.
enum GapBoundary { none, start, middle, end, only }

/// Options for [unify] / [unifyMany] / [matchPattern].
class AuOptions {
  const AuOptions({
    this.maxOccurrences = 8,
    this.pivot = AuPivot.first,
    this.collapseChains = true,
    this.typeOf,
  });

  /// Clusters above this size are sampled (the first N are unified).
  final int maxOccurrences;
  final AuPivot pivot;

  /// Collapse `a.b` / `x.y.z` differences into ONE expression hole.
  final bool collapseChains;

  /// Optional static-type oracle (resolved type text for a node) used for
  /// parameter typing; without it types are inferred syntactically.
  final String? Function(AstNode node)? typeOf;
}

/// One occurrence's value for a hole.
class HoleBinding {
  HoleBinding({
    required this.occurrence,
    required this.offset,
    required this.end,
    required this.text,
    required this.normalized,
    required this.present,
    this.nodes = const <AstNode>[],
  });

  final int occurrence;

  /// Source range in that occurrence's compilation unit (positions retained).
  final int offset;
  final int end;

  /// Exact source text of the range.
  final String text;

  /// Token-joined text (formatting-insensitive); round-trip currency.
  final String normalized;

  /// False for an absent optional gap.
  final bool present;
  final List<AstNode> nodes;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'occurrence': occurrence,
        'offset': offset,
        'end': end,
        'text': text,
        'present': present,
      };
}

/// A variable declared inside the unified region; per-occurrence names.
class BoundVar {
  BoundVar(this.id, this.names);
  final int id;
  final List<String> names;
}

/// A position where the occurrences differ.
class Hole {
  Hole({
    required this.id,
    required this.kind,
    required this.bindings,
    required this.path,
    required this.parentType,
    required this.slot,
    this.boundVarIds = const <int>[],
    this.name,
    this.conditional = false,
    this.inLoop = false,
    this.boundary = GapBoundary.none,
    this.blockStart = -1,
    this.blockEnd = -1,
    this.inRootBlock = false,
  });

  final int id;
  final HoleKind kind;
  final List<HoleBinding> bindings;

  /// Node-type path from the root, e.g. `Block/ExpressionStatement/...`.
  final String path;
  final String parentType;

  /// Slot in the parent (`MethodInvocation.methodName`, `argument`, ...).
  final String slot;

  /// Ids (into [AuResult.boundVars]) of region-bound variables the bindings use.
  final List<int> boundVarIds;

  /// Pattern variable name (matchPattern) or null.
  final String? name;

  /// Sits under `?.`, `??`, `&&`, `||`, ternary branch (evaluation must be kept).
  final bool conditional;
  final bool inLoop;
  final GapBoundary boundary;

  /// For gaps: pivot statement index range `[blockStart, blockEnd)`.
  final int blockStart;
  final int blockEnd;
  final bool inRootBlock;

  /// Index of the first hole with the same kind and value tuple ("variable
  /// sharing": equal tuples become one parameter). Set after unification.
  int group = 0;

  List<String> get values => [for (final b in bindings) b.normalized];

  int get presentCount => bindings.where((b) => b.present).length;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'kind': kind.name,
        'group': group,
        'path': path,
        'parent': parentType,
        'slot': slot,
        if (name != null) 'name': name,
        if (boundary != GapBoundary.none) 'boundary': boundary.name,
        if (conditional) 'conditional': true,
        'bindings': [for (final b in bindings) b.toJson()],
      };
}

/// Template segment (pivot token stream with holes).
sealed class TemplateSegment {
  const TemplateSegment();
}

class TokenSegment extends TemplateSegment {
  const TokenSegment(this.lexeme);
  final String lexeme;
}

class HoleSegment extends TemplateSegment {
  const HoleSegment(this.holeId);
  final int holeId;
}

class BoundSegment extends TemplateSegment {
  const BoundSegment(this.boundId);
  final int boundId;
}

/// Result of anti-unifying N nodes.
class AuResult {
  AuResult({
    required this.nodes,
    required this.pivotIndex,
    required this.segments,
    required this.holes,
    required this.boundVars,
    required this.sampledFrom,
  });

  /// The unified inputs (occurrence order).
  final List<AstNode> nodes;
  final int pivotIndex;
  final List<TemplateSegment> segments;
  final List<Hole> holes;
  final List<BoundVar> boundVars;

  /// Original input count when more than `maxOccurrences` were supplied.
  final int sampledFrom;

  int get n => nodes.length;
  AstNode get pivot => nodes[pivotIndex];

  /// True when the inputs are identical modulo renaming of bound variables.
  bool get isExact => holes.isEmpty;

  /// Holes grouped by identical (kind, values): one group = one parameter.
  List<List<Hole>> get groups {
    final m = <int, List<Hole>>{};
    for (final h in holes) {
      m.putIfAbsent(h.group, () => <Hole>[]).add(h);
    }
    return m.values.toList();
  }

  /// Token-normalised text of input [i] ([normText] of the node).
  String normalizedInput(int i) => normText(nodes[i]);

  /// Rebuilds input [i] from the template and its bindings. Always equals
  /// [normalizedInput] (the round-trip property).
  String render(int i) {
    final parts = <String>[];
    for (final s in segments) {
      final t = switch (s) {
        TokenSegment() => s.lexeme,
        HoleSegment() => holes[s.holeId].bindings[i].normalized,
        BoundSegment() => boundVars[s.boundId].names[i],
      };
      if (t.isNotEmpty) parts.add(t);
    }
    return parts.join(' ');
  }

  /// Pivot source text with each hole replaced by `replacements[holeId]`
  /// (default `«h<id>»`). Bound variables keep the pivot's names.
  String fill([Map<int, String> replacements = const <int, String>{}]) {
    final src = sourceOf(pivot);
    final base = pivot.offset;
    var text = src.substring(base, pivot.end);
    final hs = [...holes]..sort(
        (a, b) => b.bindings[pivotIndex].offset.compareTo(
          a.bindings[pivotIndex].offset,
        ),
      );
    for (final h in hs) {
      final b = h.bindings[pivotIndex];
      text = text.replaceRange(
        b.offset - base,
        b.end - base,
        replacements[h.id] ?? '«h${h.id}»',
      );
    }
    return text;
  }

  /// The template with `«hN»` placeholders.
  String get templateSource => fill();

  Map<String, dynamic> toJson() => <String, dynamic>{
        'occurrences': n,
        if (sampledFrom != n) 'sampledFrom': sampledFrom,
        'pivot': pivotIndex,
        'template': templateSource,
        'holes': [for (final h in holes) h.toJson()],
      };
}
