/// Myers diff for strings: minimal edit script (roadmap #401).
///
/// Tree-shakeable: import only this file if you need diff ops.
library;

/// Kind of diff operation in an edit script.
enum DiffOpKind {
  /// Line (or segment) is unchanged in both inputs.
  equal,

  /// Line exists only in the "new" (right) text — insert into old to get new.
  insert,

  /// Line exists only in the "old" (left) text — delete from old to get new.
  delete,
}

/// Myers-style minimal edit script between two strings (line-based).
///
/// Splits [oldText] and [newText] by newlines, computes a minimal edit script,
/// and returns a list of [DiffOp] (equal, insert, delete). Merges adjacent
/// ops of the same kind so each [DiffOp] can span multiple lines.
///
/// Example:
/// ```dart
/// final script = MyersDiffUtils.diffLines('a\nb\nc', 'a\nx\nc');
/// // [Equal('a\n'), Delete('b\n'), Insert('x\n'), Equal('c')] (conceptually)
/// ```
abstract final class MyersDiffUtils {
  /// Computes a minimal line-based edit script transforming [oldText] into
  /// [newText], returned as merged [DiffOp]s (equal, insert, delete).
  ///
  /// Both inputs are split on `\n` before diffing, and adjacent ops of the same
  /// kind are merged so each [DiffOp] may span multiple lines.
  ///
  /// Example:
  /// ```dart
  /// final script = MyersDiffUtils.diffLines('a\nb\nc', 'a\nx\nc');
  /// // equal('a\n'), delete('b\n'), insert('x\n'), equal('c')
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  static List<DiffOp> diffLines(String oldText, String newText) {
    final List<String> a = _splitLines(oldText);
    final List<String> b = _splitLines(newText);
    final List<_Edit> raw = _myers(a: a, b: b);
    return _mergeOps(edits: raw, a: a, b: b);
  }

  // Splits into lines that keep their trailing newline, so the diff can rejoin
  // tokens into exactly the original text. A final newline-less segment is kept.
  static List<String> _splitLines(String s) {
    if (s.isEmpty) return <String>[];
    final List<String> out = <String>[];
    int start = 0;
    for (int i = 0; i < s.length; i++) {
      // End each line one past its newline so the delimiter stays attached.
      // i and start are code-unit indexes, so slice with code-unit substring;
      // the grapheme-indexed substringSafe used before mis-split lines (and
      // duplicated or lost text) whenever a line held emoji.
      if (s[i] == '\n') {
        out.add(s.substring(start, i + 1));
        start = i + 1;
      }
    }
    // Trailing text after the last newline (no terminator) is the final line.
    if (start < s.length) out.add(s.substring(start));
    return out;
  }

  MyersDiffUtils._();
}

/// A single operation in a minimal edit script.
///
/// For line-based diff, [text] is one or more lines (may include newline).
/// Adjacent equal/insert/delete ops with the same kind are merged
/// so that [text] can represent a multi-line segment.
class DiffOp {
  /// Creates an edit operation of the given [kind] carrying its segment [text].
  /// Audited: 2026-06-12 11:26 EDT
  const DiffOp(DiffOpKind kind, String text) : _kind = kind, _text = text;

  final DiffOpKind _kind;

  /// The kind of edit (equal, insert, or delete).
  /// Audited: 2026-06-12 11:26 EDT
  DiffOpKind get kind => _kind;
  final String _text;

  /// The segment text for this operation.
  /// Audited: 2026-06-12 11:26 EDT
  String get text => _text;

  @override
  String toString() => 'DiffOp($_kind, ${_text.length} chars)';
}

class _Edit {
  const _Edit(DiffOpKind kind, int indexA, int indexB)
    : _kind = kind,
      _indexA = indexA,
      _indexB = indexB;
  final DiffOpKind _kind;
  final int _indexA;
  final int _indexB;

  @override
  String toString() => '_Edit($_kind, indexA: $_indexA, indexB: $_indexB)';
}

List<_Edit> _myers({required List<String> a, required List<String> b}) {
  final int n = a.length;
  final int m = b.length;
  // Classic longest-common-subsequence DP table. dp[i][j] = length of the LCS of
  // the first i lines of a and first j lines of b. Row/column 0 stay zero as the
  // empty-prefix base case, which is why indexing uses a[i-1]/b[j-1].
  final List<List<int>> dp = List.generate(n + 1, (_) => List.filled(m + 1, 0));
  for (int i = 1; i <= n; i++) {
    for (int j = 1; j <= m; j++) {
      // Matching lines extend the diagonal LCS by one; otherwise inherit the
      // better of dropping a line from a or from b.
      if (a[i - 1] == b[j - 1]) {
        dp[i][j] = dp[i - 1][j - 1] + 1;
      } else {
        dp[i][j] = dp[i - 1][j] > dp[i][j - 1] ? dp[i - 1][j] : dp[i][j - 1];
      }
    }
  }
  // Backtrack from the bottom-right corner to recover the edit script. Edits are
  // collected in reverse (end-to-start) and reversed once at the return.
  int i = n;
  int j = m;
  final List<_Edit> edits = <_Edit>[];
  while (i > 0 || j > 0) {
    if (i > 0 && j > 0 && a[i - 1] == b[j - 1]) {
      // On the LCS diagonal: this line is unchanged, step both cursors back.
      edits.add(_Edit(DiffOpKind.equal, i - 1, j - 1));
      i--;
      j--;
    } else if (j > 0 && (i == 0 || dp[i][j - 1] >= dp[i - 1][j])) {
      // Prefer insert when the left neighbor is at least as good. The >= tie-break
      // makes insertions come out before deletions at equal-cost forks, giving a
      // stable, deterministic script.
      edits.add(_Edit(DiffOpKind.insert, i, j - 1));
      j--;
    } else {
      edits.add(_Edit(DiffOpKind.delete, i - 1, j));
      i--;
    }
  }
  return List<_Edit>.of(edits.reversed);
}

List<DiffOp> _mergeOps({
  required List<_Edit> edits,
  required List<String> a,
  required List<String> b,
}) {
  // Coalesce the per-token edit script into runs: consecutive edits of the same
  // kind (equal / insert / delete) become one DiffOp carrying their joined text,
  // so callers get "−this whole line / +that whole line" instead of char-by-char.
  final List<DiffOp> result = List.filled(edits.length, DiffOp(DiffOpKind.equal, ''));
  int resultIndex = 0;
  final StringBuffer buf = StringBuffer();
  int idx = 0;
  while (idx < edits.length) {
    final DiffOpKind k = edits[idx]._kind;
    buf.clear();
    // Consume the maximal run of the current kind, pulling text from the source
    // it refers to: equal/delete read from a, insert reads from b.
    int i = idx;
    while (i < edits.length && edits[i]._kind == k) {
      if (k == DiffOpKind.equal) {
        buf.write(a[edits[i]._indexA]);
      } else if (k == DiffOpKind.insert) {
        buf.write(b[edits[i]._indexB]);
      } else {
        buf.write(a[edits[i]._indexA]);
      }
      i++;
    }
    result[resultIndex++] = DiffOp(k, buf.toString());
    idx = i;
  }
  // result was sized to the edit count (an upper bound); trim to the runs made.
  return result.sublist(0, resultIndex);
}
