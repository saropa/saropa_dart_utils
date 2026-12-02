/// Line/offset helpers, EOL and BOM handling, parse validation.
library;

import 'dart:convert';

import 'package:analyzer/dart/analysis/utilities.dart';

/// A decoded file: text without BOM, plus what is needed to write it back
/// byte-faithfully.
class SourceFile {
  SourceFile(this.text, {required this.bom, required this.eol});

  /// Decodes [bytes]; returns null if not valid UTF-8.
  static SourceFile? decode(List<int> bytes) {
    bool bom = false;
    List<int> b = bytes;
    if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
      bom = true;
      b = b.sublist(3);
    }
    final String text;
    try {
      text = utf8.decode(b);
    } on FormatException {
      return null;
    }
    return SourceFile(text, bom: bom, eol: detectEol(text));
  }

  final String text;
  final bool bom;
  final String eol;

  List<int> encode(String newText) => <int>[
        if (bom) ...<int>[0xEF, 0xBB, 0xBF],
        ...utf8.encode(newText),
      ];
}

/// Dominant line ending of [text] (`\r\n` wins ties only if majority).
String detectEol(String text) {
  int crlf = 0, lf = 0;
  for (int i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) {
      if (i > 0 && text.codeUnitAt(i - 1) == 0x0D) {
        crlf++;
      } else {
        lf++;
      }
    }
  }
  return crlf > lf ? '\r\n' : '\n';
}

/// Rewrites every line break in [s] to [eol].
String normalizeEol(String s, String eol) =>
    s.replaceAll(RegExp(r'\r\n|\r|\n'), eol);

/// Offsets of the start of each line (breaks: \r\n, \n, \r).
List<int> lineStarts(String text) {
  final List<int> starts = <int>[0];
  for (int i = 0; i < text.length; i++) {
    final int c = text.codeUnitAt(i);
    if (c == 0x0A) {
      starts.add(i + 1);
    } else if (c == 0x0D) {
      if (i + 1 < text.length && text.codeUnitAt(i + 1) == 0x0A) i++;
      starts.add(i + 1);
    }
  }
  return starts;
}

/// Converts 1-based line/col to an offset; null when out of bounds.
int? toOffset(String text, List<int> starts, int line, int col) {
  if (line < 1 || line > starts.length || col < 1) return null;
  final int off = starts[line - 1] + col - 1;
  final int lineEnd = line < starts.length ? starts[line] : text.length;
  return off > lineEnd ? null : off;
}

/// Number of syntax errors when parsing [text] as Dart.
int syntaxErrorCount(String text) =>
    parseString(content: text, throwIfDiagnostics: false).errors.length;
