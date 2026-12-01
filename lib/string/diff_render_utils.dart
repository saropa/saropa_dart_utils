/// Diff → colored/HTML/ANSI unified diff renderer (roadmap #402).
library;

import 'myers_diff_utils.dart';

const String _kDiffPrefixSpace = ' ';
const String _kDiffPrefixMinus = '-';
const String _kDiffPrefixPlus = '+';
const String _kColorRed = 'red';
const String _kColorGreen = 'green';
const String _kCssDiffRemove = 'diff-remove';
const String _kCssDiffAdd = 'diff-add';
const String _kCssDiffContext = 'diff-context';
const String _kAmp = '&';
const String _kAmpEsc = '&amp;';
const String _kLt = '<';
const String _kLtEsc = '&lt;';
const String _kGt = '>';
const String _kGtEsc = '&gt;';
const String _kQuot = '"';
const String _kQuotEsc = '&quot;';

/// Format for unified diff output.
enum DiffOutputFormat {
  /// Plain text with +/- prefix (no color).
  plain,

  /// ANSI escape codes for terminal (green add, red remove).
  ansi,

  /// HTML spans with classes (add/remove for styling).
  html,
}

/// Renders a list of [DiffOp] to a unified-diff-style string.
///
/// [ops] is typically from [MyersDiffUtils.diffLines]. [contextLines] limits
/// how many unchanged lines are shown in a run of equal ops (first and last
/// [contextLines] each); use a large value to show all.
/// Audited: 2026-06-12 11:26 EDT
String renderUnifiedDiff(
  List<DiffOp> ops, {
  DiffOutputFormat format = DiffOutputFormat.plain,
  // ignore: saropa_lints/avoid_unused_parameters -- reserved for context hunk size
  int contextLines = 3,
}) {
  final StringBuffer out = StringBuffer();
  for (final DiffOp op in ops) {
    final String raw = op.text;
    if (raw.isEmpty) continue;
    final List<String> lines = raw.endsWith('\n')
        ? raw
              .replaceRange(raw.length - 1, raw.length, '')
              .split('\n')
              .map((String l) => '$l\n')
              // ignore: saropa_lints/avoid_large_list_copy -- needs an independent mutable copy to rewrite the last line below
              .toList()
        // ignore: saropa_lints/avoid_large_list_copy -- needs an independent mutable copy to rewrite the last line below
        : raw.split('\n').map((String l) => '$l\n').toList();
    if (!raw.endsWith('\n') && lines.isNotEmpty) {
      lines[lines.length - 1] = lines.last.replaceFirst(RegExp(r'\n$'), '');
    }
    final List<String> toEmit = op.kind == DiffOpKind.equal && lines.length > 2 * contextLines
        ? <String>[
            ...lines.take(contextLines),
            '${_kDiffPrefixSpace} ... ${lines.length - 2 * contextLines} lines omitted ...\n',
            ...lines.skip(lines.length - contextLines),
          ]
        : lines;
    for (final String line in toEmit) {
      switch (op.kind) {
        case DiffOpKind.equal:
          out.write(_prefix(format, _kDiffPrefixSpace, line, null));
          break;
        case DiffOpKind.delete:
          out.write(_prefix(format, _kDiffPrefixMinus, line, _kColorRed));
          break;
        case DiffOpKind.insert:
          out.write(_prefix(format, _kDiffPrefixPlus, line, _kColorGreen));
          break;
      }
    }
  }
  return out.toString();
}

// Renders one diff line — its marker [prefix] (+/-/space) and text — in the
// requested output format. Plain ignores [color]; ANSI wraps in SGR escape
// codes; HTML wraps in a CSS-classed span and escapes the text. A null/other
// color falls through to the unstyled/context form in each format.
String _prefix(DiffOutputFormat format, String prefix, String line, String? color) {
  switch (format) {
    case DiffOutputFormat.plain:
      // Plain text: no styling, so color is irrelevant.
      return '$prefix $line';
    case DiffOutputFormat.ansi:
      // Terminal: red SGR code for removals, green for additions, else plain.
      if (color == _kColorRed) {
        return '\u001b[31m$prefix $line\u001b[0m';
      }
      if (color == _kColorGreen) {
        return '\u001b[32m$prefix $line\u001b[0m';
      }
      return '$prefix $line';
    case DiffOutputFormat.html:
      // HTML: CSS-classed span per change kind; text escaped so it stays inert.
      if (color == _kColorRed) {
        return '<span class="$_kCssDiffRemove">$prefix ${_escapeHtml(line)}</span>';
      }
      if (color == _kColorGreen) {
        return '<span class="$_kCssDiffAdd">$prefix ${_escapeHtml(line)}</span>';
      }
      return '<span class="$_kCssDiffContext">$prefix ${_escapeHtml(line)}</span>';
  }
}

String _escapeHtml(String s) => s
    .replaceAll(_kAmp, _kAmpEsc)
    .replaceAll(_kLt, _kLtEsc)
    .replaceAll(_kGt, _kGtEsc)
    .replaceAll(_kQuot, _kQuotEsc);
