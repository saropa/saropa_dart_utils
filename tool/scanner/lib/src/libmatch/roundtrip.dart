/// Round-trip proof: inline the util body at the call site with the bound
/// arguments, canonicalise it with the shared normaliser and compare it,
/// token for token, with the original project snippet.
///
/// A passing proof means: the replacement call expands to code that is
/// syntactically identical to the project snippet modulo renaming of locals,
/// formatting, comments, `final`/`var`/type annotations (stripped by the
/// normaliser) and redundant parentheses around substituted arguments.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import '../normalize/normalize.dart';
import 'call_builder.dart';
import 'project_unit.dart' show WinKind;
import 'util_model.dart';

class ProofResult {
  const ProofResult(this.ok, [this.reason = '']);
  final bool ok;
  final String reason;
}

class _Inlined {
  _Inlined(this.text, this.open, this.close, this.error);
  final String text;
  final Set<int> open;
  final Set<int> close;
  final String? error;
}

/// Util body with every hole replaced by its bound text (arguments wrapped in
/// parentheses where needed; marker positions reported relative to the body).
_Inlined _inline(
  UtilMember m,
  Map<int, BoundHole> holes, {
  required bool renameLocals,
}) {
  final names = m.bodyNames;
  final header = 'dynamic __t(${names.map((n) => 'dynamic $n').join(', ')}) ';
  final src = m.bodyIsExpr ? '$header=> ${m.body};' : '$header${m.body}';
  final parsed = parseString(content: src, throwIfDiagnostics: false);
  if (parsed.errors.isNotEmpty)
    return _Inlined('', {}, {}, 'util body does not parse');
  final fn = parsed.unit.declarations.first as FunctionDeclaration;
  final body = fn.functionExpression.body;
  final AstNode node = body is ExpressionFunctionBody ? body.expression : body;

  final locals = _Locals();
  node.accept(locals);
  final localNames = <String>{...locals.names}..removeAll(names);
  var counter = 0;
  final rename = <String, String>{
    if (renameLocals)
      for (final n in localNames) n: '__u${counter++}',
  };

  final edits = <_Edit>[];
  for (final t in locals.declTokens) {
    final r = rename[t.lexeme];
    if (r != null) edits.add(_Edit(t.offset, t.end, r, false));
  }
  final v = _Subst(names, rename, holes, m, edits);
  node.accept(v);
  if (v.failed != null) return _Inlined('', {}, {}, v.failed);
  edits.sort((a, b) => a.start.compareTo(b.start));

  // Apply ascending, remembering where marker parentheses land.
  final sb = StringBuffer();
  final markerOpen = <int>{};
  final markerClose = <int>{};
  var cur = node.offset;
  var outLen = 0;
  void emit(String s) {
    sb.write(s);
    outLen += s.length;
  }

  for (final e in edits) {
    if (e.start < cur) return _Inlined('', {}, {}, 'overlapping substitutions');
    emit(src.substring(cur, e.start));
    if (e.wrap) {
      markerOpen.add(outLen);
      emit('(');
      emit(e.text);
      markerClose.add(outLen);
      emit(')');
    } else {
      emit(e.text);
    }
    cur = e.end;
  }
  emit(src.substring(cur, node.end));
  return _Inlined(sb.toString(), markerOpen, markerClose, null);
}

/// The util body with each hole replaced by the text in [holes] (locals keep
/// their names). Used to derive catalog patterns; null when it cannot be built.
String? substituteHoles(UtilMember m, Map<int, BoundHole> holes) {
  final r = _inline(m, holes, renameLocals: false);
  return r.error == null ? r.text : null;
}

/// Inlines [m] with [holes] (project texts) and compares it with
/// [windowText] of kind [kind].
ProofResult proveInline(
  UtilMember m,
  Map<int, BoundHole> holes,
  String windowText,
  WinKind kind,
) {
  final inl = _inline(m, holes, renameLocals: true);
  if (inl.error != null) return ProofResult(false, inl.error!);
  final inlinedBody = inl.text;
  final markerOpen = inl.open;
  final markerClose = inl.close;

  const head = 'dynamic __w() ';
  final String a;
  final String b;
  final int aBodyStart; // where the inlined body text starts inside [a]
  int aFrom;
  int aTo;
  int bFrom;
  int bTo;
  var dropOuter = false;
  if (kind == WinKind.expr) {
    if (!m.bodyIsExpr)
      return const ProofResult(false, 'block util against expression window');
    a = '$head=> $inlinedBody;';
    b = '$head=> $windowText;';
    aBodyStart = head.length + 3;
    aFrom = aBodyStart;
    aTo = aBodyStart + inlinedBody.length;
    bFrom = head.length + 3;
    bTo = b.length - 1;
  } else {
    b = '$head{ $windowText }';
    bFrom = head.length + 2;
    bTo = b.length - 2;
    if (m.bodyIsExpr) {
      a = '$head{ return $inlinedBody; }';
      aBodyStart = head.length + 9;
      aFrom = head.length + 2;
      aTo = a.length - 2;
    } else {
      a = '$head$inlinedBody';
      aBodyStart = head.length;
      aFrom = head.length;
      aTo = a.length;
      dropOuter = true;
    }
  }
  final open = <int>{for (final o in markerOpen) o + aBodyStart};
  final close = <int>{for (final o in markerClose) o + aBodyStart};

  final ua = normalizeSource(a);
  final ub = normalizeSource(b);
  if (ua.hasErrors || ub.hasErrors)
    return const ProofResult(false, 'inlined text does not parse');
  var ta = ua.tokens.where((t) => t.offset >= aFrom && t.end <= aTo).toList();
  final tb = ub.tokens.where((t) => t.offset >= bFrom && t.end <= bTo).toList();
  if (dropOuter && ta.length >= 2) ta = ta.sublist(1, ta.length - 1);
  var ia = 0;
  var ib = 0;
  final skipClose = <int>{};
  final typeBinding = <String, String>{};
  final rawLocals = <String, String>{};
  final interpMap = <String, String>{};
  final interpMapped = <String>{};
  while (ia < ta.length || ib < tb.length) {
    if (ia < ta.length) {
      final x = ta[ia];
      if (open.contains(x.offset) &&
          x.text == '(' &&
          (ib >= tb.length ||
              tb[ib].text != '(' ||
              !_sameAhead(ta, ia, tb, ib))) {
        // Redundant argument parentheses: skip the pair.
        final closeOff = _matchingClose(ta, ia, close);
        if (closeOff != null) skipClose.add(closeOff);
        ia++;
        continue;
      }
      if (skipClose.contains(x.offset)) {
        ia++;
        continue;
      }
    }
    if (ia >= ta.length || ib >= tb.length)
      return const ProofResult(false, 'token count differs');
    final x = ta[ia];
    final y = tb[ib];
    if (m.typeParams.contains(x.text)) {
      // Type parameter: consume one project type (name, <args>, ?).
      final end = _typeEnd(tb, ib);
      if (end == null)
        return ProofResult(
          false,
          'type argument differs: ${x.text} vs ${y.text}',
        );
      final text = tb.sublist(ib, end).map((t) => t.text).join(' ');
      final prev = typeBinding[x.text];
      if (prev != null && prev != text)
        return ProofResult(false, 'type parameter ${x.text} bound twice');
      typeBinding[x.text] = text;
      ia++;
      ib = end;
      continue;
    }
    if (x.text != y.text) {
      // The normaliser leaves contextual identifiers (`part`, `source`, ...)
      // un-renamed on the project side: accept a consistent one-to-one mapping.
      if (localTokenRe.hasMatch(x.text) && unrenamedNames.contains(y.text)) {
        final prev = rawLocals[x.text];
        if (prev == y.text ||
            (prev == null && !rawLocals.containsValue(y.text))) {
          rawLocals[x.text] = y.text;
          ia++;
          ib++;
          continue;
        }
      }
      return ProofResult(false, 'token differs: ${x.text} vs ${y.text}');
    }
    if (isLiteralText(x.text)) {
      final lx = litValue(ua.source.substring(x.offset, x.end));
      final ly = litValue(ub.source.substring(y.offset, y.end));
      if (lx != ly) {
        final bothInterp = lx.startsWith('i:') && ly.startsWith('i:');
        if (!bothInterp || !interpAlphaEqual(lx, ly, interpMap, interpMapped)) {
          return ProofResult(false, 'literal differs: $lx vs $ly');
        }
      }
    }
    ia++;
    ib++;
  }
  return const ProofResult(true);
}

int? _typeEnd(List<CanonToken> t, int i) {
  if (i >= t.length) return null;
  final c = t[i].text.isEmpty ? 0 : t[i].text.codeUnitAt(0);
  final ident =
      (c >= 0x61 && c <= 0x7a) || (c >= 0x41 && c <= 0x5a) || c == 0x5f;
  if (!ident) return null;
  var q = i + 1;
  if (q < t.length && t[q].text == '<') {
    var d = 0;
    while (q < t.length) {
      final x = t[q].text;
      if (x == '<') d++;
      if (x == '>') d--;
      if (x == '>>') d -= 2;
      q++;
      if (d <= 0) break;
    }
    if (d != 0) return null;
  }
  if (q < t.length && t[q].text == '?') q++;
  return q;
}

bool _sameAhead(List<CanonToken> ta, int ia, List<CanonToken> tb, int ib) {
  // Keep a marker paren only when the project snippet has a paren here too and
  // the following token agrees.
  if (ia + 1 >= ta.length || ib + 1 >= tb.length) return false;
  return ta[ia + 1].text == tb[ib + 1].text;
}

int? _matchingClose(List<CanonToken> ta, int ia, Set<int> close) {
  var depth = 0;
  for (var i = ia; i < ta.length; i++) {
    if (ta[i].text == '(') depth++;
    if (ta[i].text == ')') {
      depth--;
      if (depth == 0) return close.contains(ta[i].offset) ? ta[i].offset : null;
    }
  }
  return null;
}

class _Edit {
  _Edit(this.start, this.end, this.text, this.wrap);
  final int start;
  final int end;
  final String text;
  final bool wrap;
}

class _Locals extends RecursiveAstVisitor<void> {
  final Set<String> names = <String>{};
  final List<Token> declTokens = <Token>[];

  void _add(Token t) {
    names.add(t.lexeme);
    declTokens.add(t);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    _add(node.name);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    _add(node.name);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final n = node.name;
    if (n != null) _add(n);
    super.visitSimpleFormalParameter(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    final e = node.exceptionParameter;
    final s = node.stackTraceParameter;
    if (e != null) _add(e.name);
    if (s != null) _add(s.name);
    super.visitCatchClause(node);
  }
}

class _Subst extends RecursiveAstVisitor<void> {
  _Subst(this.names, this.rename, this.holes, this.m, this.edits);

  final List<String> names;
  final Map<String, String> rename;
  final Map<int, BoundHole> holes;
  final UtilMember m;
  final List<_Edit> edits;
  String? failed;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final par = node.parent;
    if (par is PrefixedIdentifier && par.identifier == node) return;
    if (par is PropertyAccess && par.propertyName == node) return;
    if (par is MethodInvocation &&
        par.methodName == node &&
        (par.target != null || par.isCascaded))
      return;
    if (par is Label || par is ConstructorFieldInitializer) return;
    if (par is Annotation || par is ConstructorName) return;
    final shorthand =
        par is InterpolationExpression &&
        par.leftBracket.type == TokenType.STRING_INTERPOLATION_IDENTIFIER;
    final idx = names.indexOf(node.name);
    if (idx >= 0) {
      final h = holes[idx];
      String text;
      var wrap = false;
      if (h != null) {
        text = h.text;
        wrap = needsParens(h.tokens);
      } else {
        final pi = idx - (m.hasReceiver ? 1 : 0);
        final def = pi >= 0 && pi < m.params.length
            ? m.params[pi].defaultText
            : null;
        if (def == null) {
          failed = 'parameter `${node.name}` has no binding';
          return;
        }
        text = def;
      }
      if (shorthand) {
        edits.add(
          _Edit(par.offset, par.end, '\${${wrap ? '($text)' : text}}', false),
        );
      } else {
        edits.add(_Edit(node.offset, node.end, text, wrap));
      }
      return;
    }
    final r = rename[node.name];
    if (r != null) {
      if (shorthand) {
        edits.add(_Edit(par.offset, par.end, '\${$r}', false));
      } else {
        edits.add(_Edit(node.offset, node.end, r, false));
      }
    }
  }
}
