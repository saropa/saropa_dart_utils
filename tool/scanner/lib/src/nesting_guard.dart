/// Cheap pre-scan that keeps hostile, extremely deep sources away from the
/// recursive analyzer passes (hashers, matchers) that would overflow the stack.
library;

/// Deepest bracket nesting parsed.
const int maxNestingDepth = 1500;

/// Longest binary-operator / `.` / `?` chain (terms) accepted in one expression.
const int maxOperatorChain = 2000;

/// Why [src] is too deep for the recursive analyzer passes (null = fine).
///
/// Cheap linear pre-scan that ignores comments and strings: bracket nesting
/// over [maxNestingDepth], or more than [maxOperatorChain] operators (`+ - * /
/// % & | ^ ? . ~`) in one expression (a flat `a+a+...` chain has no brackets
/// but makes the AST as deep as it is long). Chains end at `;`, `,`, `{`, `}`
/// and at the bracket level they live in.
String? nestingProblem(String src) {
  final chain = <int>[0];
  var depth = 0;
  final n = src.length;
  for (var i = 0; i < n; i++) {
    final c = src.codeUnitAt(i);
    switch (c) {
      case 0x2F: // '/'
        if (i + 1 < n && src.codeUnitAt(i + 1) == 0x2F) {
          while (i < n && src.codeUnitAt(i) != 0x0A) {
            i++;
          }
          continue;
        }
        if (i + 1 < n && src.codeUnitAt(i + 1) == 0x2A) {
          final e = src.indexOf('*/', i + 2);
          i = e < 0 ? n : e + 1;
          continue;
        }
        if (++chain[chain.length - 1] > maxOperatorChain)
          return 'over $maxOperatorChain operator-chain terms';
      case 0x27 || 0x22: // quotes
        final triple = i + 2 < n &&
            src.codeUnitAt(i + 1) == c &&
            src.codeUnitAt(i + 2) == c;
        if (triple) {
          final e = src.indexOf(String.fromCharCode(c) * 3, i + 3);
          i = e < 0 ? n : e + 2;
        } else {
          i++;
          while (i < n && src.codeUnitAt(i) != c && src.codeUnitAt(i) != 0x0A) {
            if (src.codeUnitAt(i) == 0x5C) i++;
            i++;
          }
        }
      case 0x28 || 0x5B: // ( [
        if (++depth > maxNestingDepth)
          return 'over $maxNestingDepth bracket levels';
        chain.add(0);
      case 0x29 || 0x5D: // ) ]
        if (chain.length > 1) {
          chain.removeLast();
          depth--;
        }
      case 0x7B: // {
        if (++depth > maxNestingDepth)
          return 'over $maxNestingDepth bracket levels';
        chain.add(0);
      case 0x7D: // }
        if (chain.length > 1) {
          chain.removeLast();
          depth--;
        }
        chain[chain.length - 1] = 0;
      case 0x3B || 0x2C: // ; ,
        chain[chain.length - 1] = 0;
      case 0x2B ||
            0x2D ||
            0x2A ||
            0x25 ||
            0x26 ||
            0x7C ||
            0x5E ||
            0x3F ||
            0x2E ||
            0x7E:
        if (++chain[chain.length - 1] > maxOperatorChain)
          return 'over $maxOperatorChain operator-chain terms';
    }
  }
  return null;
}
