/// Extracts candidate clone blocks from a Dart source file.
library;

import 'dart:typed_data';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/analysis/utilities.dart';

import 'block_normalizer.dart';
import 'clone_models.dart';
import 'hashing.dart';

/// Everything extracted from one file. Sendable between isolates.
class FileUnit {
  FileUnit(
    this.path,
    this.source,
    this.tokens,
    this.blocks,
    this.lineStarts, [
    List<StmtList>? stmtLists,
  ]) : stmtLists = stmtLists ?? <StmtList>[];

  /// Statement lists with at least `minStatements` statements (run finder).
  final List<StmtList> stmtLists;

  final String path;
  final String source;
  final List<NormToken> tokens;
  final List<CloneBlock> blocks;
  final List<int> lineStarts;

  /// 1-based line/col for a character [offset].
  (int, int) lineCol(int offset) {
    var lo = 0;
    var hi = lineStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (lineStarts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return (lo + 1, offset - lineStarts[lo] + 1);
  }

  CodeRange rangeOf(int offset, int end) {
    final a = lineCol(offset);
    final b = lineCol(end);
    return CodeRange(a.$1, a.$2, b.$1, b.$2);
  }
}

List<int> _lineStarts(String s) {
  final r = <int>[0];
  for (var i = 0; i < s.length; i++) {
    if (s.codeUnitAt(i) == 10) r.add(i + 1);
  }
  return r;
}

const int _minExprTokens = 10;

/// Interest thresholds (meaningful = non-punctuation normalized tokens).
const int _minMeaningfulExpr = 8;
const int _minMeaningfulStmts = 12;
const int _minDistinctIdents = 3;
const double _minTokenDiversity = 0.3;

final RegExp _punctOnly = RegExp(r'^[^A-Za-z0-9_$<]+$');

/// True when tokens `[lo, hi)` carry enough structure to be a clone candidate:
/// enough non-punctuation tokens, enough distinct identifiers, and enough
/// token diversity (rejects `x; x; x;` style boilerplate).
bool _isInteresting(List<NormToken> toks, int lo, int hi, bool expression) {
  var meaningful = 0;
  final idents = <String>{};
  final kinds = <String>{};
  for (var i = lo; i < hi; i++) {
    final t = toks[i];
    if (_punctOnly.hasMatch(t.struct)) continue;
    meaningful++;
    kinds.add(t.exact);
    if (t.local != null) {
      idents.add('local:${t.local}');
    } else if (t.exact.startsWith('id:')) {
      idents.add(t.exact);
    }
  }
  if (meaningful < (expression ? _minMeaningfulExpr : _minMeaningfulStmts)) {
    return false;
  }
  if (idents.length < _minDistinctIdents) return false;
  // Diversity is judged on at most the first 60 tokens' worth of volume so
  // long (legitimately repetitive) bodies are not penalised for their length.
  final scale = meaningful < 60 ? meaningful : 60;
  return kinds.length >= _minTokenDiversity * scale;
}

/// True when the source span starts on something that cannot begin a
/// statement/expression (closing bracket, separator, comment).
bool _degenerateSpan(String source, int off, int end) {
  if (off < 0 || end > source.length || end <= off) return true;
  var i = off;
  while (i < end && source.codeUnitAt(i) <= 32) {
    i++;
  }
  if (i >= end) return true;
  final c = source[i];
  if ('})];,.'.contains(c)) return true;
  if (c == '/' &&
      i + 1 < end &&
      (source[i + 1] == '/' || source[i + 1] == '*')) {
    return true;
  }
  return false;
}

const int _maxExprTokens = 80;

/// Parses [source] and returns its candidate blocks, or null on a hard failure.
FileUnit? extractFile(
  String relPath,
  String source, {
  required int minStatements,
  BlockNormalizer normalizer = const DefaultBlockNormalizer(),
  bool emitWindows = true,
}) {
  final ParseStringResult res;
  try {
    res = parseString(
      content: source,
      throwIfDiagnostics: false,
      featureSet: FeatureSet.latestLanguageVersion(),
    );
  } on Object {
    return null;
  }
  final unit = FileUnit(
    relPath,
    source,
    <NormToken>[],
    <CloneBlock>[],
    _lineStarts(source),
  );
  final finder = _FunctionFinder((fn) {
    _processFunction(fn, unit, minStatements, normalizer, emitWindows);
  });
  res.unit.accept(finder);
  return unit;
}

/// Constructors that only assign fields and trivial getters/setters are
/// boilerplate, not clones worth reporting.
bool _trivialFunction(AstNode fn, Block block) {
  final isAccessor = fn is MethodDeclaration && (fn.isGetter || fn.isSetter);
  if (fn is ConstructorDeclaration || isAccessor) {
    return block.statements.every(
      (s) =>
          (s is ExpressionStatement && s.expression is AssignmentExpression) ||
          s is ReturnStatement ||
          s is EmptyStatement,
    );
  }
  return false;
}

class _FunctionFinder extends RecursiveAstVisitor<void> {
  _FunctionFinder(this.onFunction);
  final void Function(AstNode) onFunction;

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is CompilationUnit) {
      onFunction(node);
      return;
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    onFunction(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    onFunction(node);
  }
}

int _blockCounter = 0;

void _processFunction(
  AstNode fn,
  FileUnit unit,
  int minStatements,
  BlockNormalizer normalizer,
  bool emitWindows,
) {
  FunctionBody? body;
  String? name;
  var nameOffset = -1;
  var nameEnd = -1;
  if (fn is FunctionDeclaration) {
    body = fn.functionExpression.body;
    name = fn.name.lexeme;
    nameOffset = fn.name.offset;
    nameEnd = fn.name.end;
  } else if (fn is MethodDeclaration) {
    body = fn.body;
    name = fn.name.lexeme;
    nameOffset = fn.name.offset;
    nameEnd = fn.name.end;
  } else if (fn is ConstructorDeclaration) {
    body = fn.body;
    name = fn.name?.lexeme ?? fn.returnType.name;
  }
  if (body == null || body is EmptyFunctionBody) return;
  if (body is BlockFunctionBody && _trivialFunction(fn, body.block)) return;

  // Interest filtering applies at realistic block sizes; callers that drop
  // minStatements below 4 explicitly ask for fine-grained blocks.
  final strict = minStatements >= 4;
  final toks = normalizer.normalize(fn);
  if (toks.isEmpty) return;
  final base = unit.tokens.length;
  unit.tokens.addAll(toks);

  // first index in [toks] with offset >= o ; first index with end > e
  int lowerBound(int o) {
    var lo = 0, hi = toks.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (toks[mid].offset < o) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  int upperBound(int e) {
    var lo = 0, hi = toks.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (toks[mid].end <= e) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  void add(
    BlockKind kind,
    int off,
    int end,
    int lo,
    int hi,
    int stmts, {
    int blockId = -1,
    int windowStart = -1,
    bool isFunction = false,
  }) {
    if (hi <= lo) return;
    if (_degenerateSpan(unit.source, off, end)) return;
    if (strict &&
        !_isInteresting(
          unit.tokens,
          base + lo,
          base + hi,
          kind == BlockKind.expression,
        )) {
      return;
    }
    // The whole-function span starts at the first normalized token; on
    // error-recovered ASTs (e.g. unsupported primary-constructor syntax) the
    // name token can lie before that, which would give the util suggester a
    // negative edit range. A name outside the block span is not renameable.
    final nameOk =
        isFunction &&
        nameOffset >= off &&
        nameEnd <= end &&
        nameEnd >= nameOffset &&
        body!.offset >= off &&
        body.offset <= end;
    final b = CloneBlock(
      file: unit.path,
      kind: kind,
      tokStart: base + lo,
      tokEnd: base + hi,
      offset: off,
      end: end,
      range: unit.rangeOf(off, end),
      statementCount: stmts,
      blockId: blockId,
      windowStart: windowStart,
      enclosingName: name,
      nameOffset: nameOk ? nameOffset : -1,
      nameEnd: nameOk ? nameEnd : -1,
      bodyOffset: isFunction ? (body!.offset < off ? off : body.offset) : -1,
    );
    final h = hashSlice(unit.tokens, b.tokStart, b.tokEnd);
    b.exactHash = h.exact;
    b.structHash = h.struct;
    unit.blocks.add(b);
  }

  // Whole function.
  if (body is BlockFunctionBody &&
      body.block.statements.length >= minStatements) {
    // Start at the first real token: `fn.offset` would include the doc
    // comment, which is not part of the clone.
    add(
      BlockKind.function,
      toks.first.offset,
      fn.end,
      0,
      toks.length,
      body.block.statements.length,
      isFunction: true,
    );
  }

  // Statement windows + expressions.
  body.accept(
    _BlockVisitor((node) {
      if (node is Block) {
        final stmts = node.statements;
        if (stmts.length < minStatements) return;
        final id = _blockCounter++;
        // Per-statement ranges for the statement-run finder.
        final ts = Int32List(stmts.length), te = Int32List(stmts.length);
        final so = Int32List(stmts.length), se = Int32List(stmts.length);
        for (var i = 0; i < stmts.length; i++) {
          ts[i] = base + lowerBound(stmts[i].offset);
          te[i] = base + upperBound(stmts[i].end);
          if (te[i] < ts[i]) te[i] = ts[i];
          so[i] = stmts[i].offset;
          se[i] = stmts[i].end;
        }
        unit.stmtLists.add(
          StmtList(
            blockId: id,
            enclosingName: name,
            tokStart: ts,
            tokEnd: te,
            offset: so,
            end: se,
          ),
        );
        if (stmts.length > minStatements || !emitWindows) {
          // Whole-block candidate (used for near-miss detection).
          final lo = lowerBound(stmts.first.offset);
          final hi = upperBound(stmts.last.end);
          add(
            BlockKind.statements,
            stmts.first.offset,
            stmts.last.end,
            lo,
            hi,
            stmts.length,
            blockId: id,
            windowStart: wholeBlockWindow,
          );
        }
        for (var i = 0; emitWindows && i + minStatements <= stmts.length; i++) {
          final first = stmts[i];
          final last = stmts[i + minStatements - 1];
          final lo = lowerBound(first.offset);
          final hi = upperBound(last.end);
          add(
            BlockKind.statements,
            first.offset,
            last.end,
            lo,
            hi,
            minStatements,
            blockId: id,
            windowStart: i,
          );
        }
      } else if (node is Expression) {
        final lo = lowerBound(node.offset);
        final hi = upperBound(node.end);
        final n = hi - lo;
        if (n >= _minExprTokens && n <= _maxExprTokens) {
          add(BlockKind.expression, node.offset, node.end, lo, hi, 0);
        }
      }
    }),
  );
}

class _BlockVisitor extends RecursiveAstVisitor<void> {
  _BlockVisitor(this.cb);
  final void Function(AstNode) cb;

  @override
  void visitBlock(Block node) {
    cb(node);
    super.visitBlock(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    cb(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    cb(node);
    super.visitBinaryExpression(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    cb(node);
    super.visitConditionalExpression(node);
  }

  @override
  void visitCascadeExpression(CascadeExpression node) {
    cb(node);
    super.visitCascadeExpression(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    cb(node);
    super.visitInstanceCreationExpression(node);
  }
}
