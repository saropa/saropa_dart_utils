/// IR -> flat token list (the canonical token stream) with statement spans.
library;

import 'ir.dart';

const int _atom = 17;

int _binPrec(String op) {
  switch (op) {
    case '??':
      return 4;
    case '||':
      return 5;
    case '&&':
      return 6;
    case '==':
    case '!=':
      return 7;
    case '<':
    case '>':
    case '<=':
    case '>=':
    case 'as':
    case 'is':
    case 'is!':
      return 8;
    case '|':
      return 9;
    case '^':
      return 10;
    case '&':
      return 11;
    case '<<':
    case '>>':
    case '>>>':
      return 12;
    case '+':
    case '-':
      return 13;
    default:
      return 14; // * / % ~/
  }
}

/// Operator precedence class of [n] (higher binds tighter; 17 = atomic).
int precOf(N n) {
  switch (n.k) {
    case 'bin':
      return _binPrec(n.s);
    case 'not':
    case 'un':
      return 15;
    case 'post':
      return 16;
    case 'cond':
      return 3;
    case 'assign':
    case 'throw':
      return 1;
    case 'fn':
      return 0;
    case 'paren':
      return precOf(n.kids[0]);
    case 'seq':
      // A generic seq standing for a cascade / unknown expression: be safe.
      return n.s == 'cascade' ? 0 : _atom;
    default:
      return _atom;
  }
}

/// Printed form of a member.
class Printed {
  Printed(this.toks, this.spans);
  final List<PTok> toks;

  /// Token index ranges `[start, end)` of statements inside blocks.
  final List<(int, int)> spans;
}

/// Prints [root].
Printed printTree(N root) {
  final p = _Printer()..emit(root, 0);
  return Printed(p.out, p.spans);
}

class _Printer {
  final List<PTok> out = <PTok>[];
  final List<(int, int)> spans = <(int, int)>[];

  /// Synthetic tokens (keywords, braces, operators, separators) get a
  /// one-character range placed after the previous token and inside their
  /// origin node: openers at the node head, closers at its tail. This keeps
  /// the stream monotone and every token inside the statement it came from
  /// (the extractor maps statements to token windows by offset).
  void _p(N at, String lex, {int kind = kPunct, bool? tail}) {
    final closer =
        tail ?? (lex == ')' || lex == ']' || lex == '}' || lex == ';');
    final prevEnd = out.isEmpty ? at.off : out.last.end;
    var off = closer ? at.end - 1 : at.off;
    if (off < prevEnd) off = prevEnd;
    var end = off + 1;
    if (end > at.end) end = at.end;
    if (end < off) end = off;
    out.add(PTok(lex, kind, off, end));
  }

  void _stmt(N s) {
    final a = out.length;
    emit(s, 0);
    if (out.length > a) spans.add((a, out.length));
  }

  void _wrap(N n, int minPrec, void Function() body) {
    if (precOf(n) < minPrec) {
      _p(n, '(');
      body();
      _p(n, ')');
    } else {
      body();
    }
  }

  void _list(N at, List<N> items, {int minPrec = 0}) {
    for (var i = 0; i < items.length; i++) {
      if (i > 0) _p(at, ',');
      emit(items[i], minPrec);
    }
  }

  void emit(N n, int minPrec) {
    switch (n.k) {
      case 'none':
        return;
      case 'tok':
        out.add(n.t!);
      case 'id':
        out.add(PTok(n.s, kIdent, n.off, n.end));
      case 'lit':
        final kind = n.ty == 'int'
            ? kInt
            : n.ty == 'double'
                ? kDouble
                : n.ty == 'String'
                    ? kStr
                    : kPunct;
        out.add(PTok(n.s, kind, n.off, n.end));
      case 'seq':
        _wrap(n, minPrec, () {
          for (final c in n.kids) {
            emit(c, 0);
          }
        });
      case 'try':
        for (final c in n.kids) {
          emit(c, 0);
        }
      case 'paren':
        final c = n.kids[0];
        if (precOf(c) < _atom) {
          _p(n, '(');
          emit(c, 0);
          _p(n, ')');
        } else {
          emit(c, minPrec);
        }
      case 'bin':
        _wrap(n, minPrec, () {
          final pr = _binPrec(n.s);
          final right = n.s == '??';
          final nonAssoc = pr == 7 || pr == 8;
          emit(n.kids[0], right || nonAssoc ? pr + 1 : pr);
          _p(n, n.s);
          emit(n.kids[1], right ? pr : pr + 1);
        });
      case 'not':
        _wrap(n, minPrec, () {
          _p(n, '!');
          emit(n.kids[0], 15);
        });
      case 'un':
        _wrap(n, minPrec, () {
          _p(n, n.s);
          emit(n.kids[0], 15);
        });
      case 'post':
        _wrap(n, minPrec, () {
          emit(n.kids[0], 16);
          _p(n, n.s);
        });
      case 'cond':
        _wrap(n, minPrec, () {
          emit(n.kids[0], 4);
          _p(n, '?');
          emit(n.kids[1], 0);
          _p(n, ':');
          emit(n.kids[2], 1);
        });
      case 'assign':
        _wrap(n, minPrec, () {
          emit(n.kids[0], 16);
          _p(n, n.s);
          emit(n.kids[1], 1);
        });
      case 'throw':
        _wrap(n, minPrec, () {
          _p(n, 'throw');
          emit(n.kids[0], 1);
        });
      case 'prop':
        emit(n.kids[0], 16);
        if (n.s.isNotEmpty) _p(n, n.s);
        emit(n.kids[1], 0);
      case 'inv':
        emit(n.kids[0], 16);
        if (n.s.isNotEmpty) _p(n, n.s);
        emit(n.kids[1], 0);
        out.addAll(n.ta);
        emit(n.kids[2], 0);
      case 'args':
        _p(n, '(');
        _list(n, n.kids);
        _p(n, ')');
      case 'named':
        out.add(PTok(n.s, kIdent, n.off, n.end, label: true));
        _p(n, ':');
        emit(n.kids[0], 0);
      case 'list':
        if (n.s == 'const') _p(n, 'const');
        out.addAll(n.ta);
        _p(n, '[');
        _list(n, n.kids);
        _p(n, ']');
      case 'spread':
        _p(n, n.s);
        emit(n.kids[0], 0);
      case 'efor':
        _p(n, 'for');
        _p(n, '(');
        emit(n.kids[0], 0);
        _p(n, 'in');
        emit(n.kids[1], 0);
        _p(n, ')', tail: false);
        emit(n.kids[2], 0);
      case 'eif':
        _p(n, 'if');
        _p(n, '(');
        emit(n.kids[0], 0);
        _p(n, ')', tail: false);
        emit(n.kids[1], 0);
        if (n.kids.length > 2) {
          _p(n, 'else');
          emit(n.kids[2], 0);
        }
      case 'fn':
        _wrap(n, minPrec, () {
          emit(n.kids[0], 0);
          if (n.s.startsWith('async')) _p(n, 'async');
          if (n.s.startsWith('sync')) _p(n, 'sync');
          if (n.s.endsWith('*')) _p(n, '*');
          final b = n.kids[1];
          if (b.k == 'block') {
            emit(b, 0);
          } else {
            _p(n, '=>');
            emit(b, 0);
          }
        });
      case 'params':
        _p(n, '(');
        for (var i = 0; i < n.kids.length; i++) {
          if (i > 0) _p(n, ',');
          out.add(n.kids[i].t!);
        }
        _p(n, ')');
      case 'block':
        _p(n, '{');
        for (final s in n.kids) {
          _stmt(s);
        }
        _p(n, '}');
      case 'expr':
        emit(n.kids[0], 0);
        _p(n, ';');
      case 'decl':
        if (n.s == 'const') _p(n, 'const');
        emit(n.kids[0], 0);
        if (n.kids.length > 1) {
          _p(n, '=');
          emit(n.kids[1], 0);
        }
        _p(n, ';');
      case 'ret':
        _p(n, 'return');
        if (n.kids.isNotEmpty) emit(n.kids[0], 0);
        _p(n, ';');
      case 'if':
        _p(n, 'if');
        _p(n, '(');
        emit(n.kids[0], 0);
        _p(n, ')', tail: false);
        emit(n.kids[1], 0);
        if (n.kids.length > 2) {
          _p(n, 'else');
          emit(n.kids[2], 0);
        }
      case 'foreach':
        if (n.s == 'await') _p(n, 'await');
        _p(n, 'for');
        _p(n, '(');
        emit(n.kids[0], 0);
        _p(n, 'in');
        emit(n.kids[1], 0);
        _p(n, ')', tail: false);
        emit(n.kids[2], 0);
      case 'jump':
        _p(n, n.s);
        for (final c in n.kids) {
          emit(c, 0);
        }
        _p(n, ';');
      default:
        throw StateError('unprintable kind ${n.k}');
    }
  }
}
