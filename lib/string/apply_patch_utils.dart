/// Apply patch (edit script) to string with validation (roadmap #403).
library;

import 'myers_diff_utils.dart';
import 'string_extensions.dart';

/// Result of applying a patch.
sealed class ApplyPatchUtils {
  const ApplyPatchUtils();
}

/// Patch applied successfully; [text] is the result.
final class ApplyPatchSuccess extends ApplyPatchUtils {
  /// Creates a success result wrapping the patched [text].
  /// Audited: 2026-06-12 11:26 EDT
  const ApplyPatchSuccess(String text) : _text = text;
  final String _text;

  /// The fully patched output text.
  /// Audited: 2026-06-12 11:26 EDT
  String get text => _text;

  @override
  String toString() => 'ApplyPatchSuccess(text: ${_text.length} chars)';
}

/// Patch could not be applied; [message] describes the conflict or error.
final class ApplyPatchConflict extends ApplyPatchUtils {
  /// Creates a conflict result whose [message] describes why the patch failed.
  /// Audited: 2026-06-12 11:26 EDT
  const ApplyPatchConflict(String message) : _message = message;
  final String _message;

  /// Human-readable description of the conflict or error that blocked the patch.
  /// Audited: 2026-06-12 11:26 EDT
  String get message => _message;

  @override
  String toString() => 'ApplyPatchConflict(message: $_message)';
}

/// Applies an edit script [ops] to [baseText] (line-based).
///
/// Reconstructs text by taking lines from [baseText] for equal/delete and
/// from [ops] for insert. Validates that equal segments match [baseText];
/// returns [ApplyPatchConflict] if they do not.
/// Audited: 2026-06-12 11:26 EDT
ApplyPatchUtils applyPatch(String baseText, List<DiffOp> ops) {
  final List<String> lines = _splitLines(baseText);
  int lineIndex = 0;
  final StringBuffer out = StringBuffer();
  // lineIndex is the cursor into baseText. equal/delete consume base lines and
  // must match what the patch expected (the patch is rejected otherwise, so a
  // stale patch can't corrupt mismatched text); insert emits without consuming.
  for (final DiffOp op in ops) {
    final List<String> opLines = _opToLines(op.text);
    switch (op.kind) {
      case DiffOpKind.equal:
        for (final String ln in opLines) {
          if (lineIndex >= lines.length) {
            return ApplyPatchConflict(
              'Expected line "${ln.trimRight()}" but base has no more lines',
            );
          }
          final String baseLine = lines[lineIndex];
          if (baseLine != ln) {
            return ApplyPatchConflict(
              'Conflict at line ${lineIndex + 1}: expected "${ln.trimRight()}", got "${baseLine.trimRight()}"',
            );
          }
          out.write(baseLine);
          lineIndex++;
        }
        break;
      case DiffOpKind.delete:
        for (final String ln in opLines) {
          if (lineIndex >= lines.length) {
            return ApplyPatchConflict(
              'Delete expected "${ln.trimRight()}" but base has no more lines',
            );
          }
          final String baseLine = lines[lineIndex];
          if (baseLine != ln) {
            return ApplyPatchConflict(
              'Conflict at line ${lineIndex + 1}: delete expected "${ln.trimRight()}", got "${baseLine.trimRight()}"',
            );
          }
          lineIndex++;
        }
        break;
      case DiffOpKind.insert:
        for (final String ln in opLines) {
          out.write(ln);
        }
        break;
    }
  }
  // The patch must account for every base line; leftover base lines mean the
  // patch was built against a shorter/different base, so reject rather than
  // silently truncate them.
  if (lineIndex < lines.length) {
    return ApplyPatchConflict('Base has ${lines.length - lineIndex} extra lines after patch');
  }
  return ApplyPatchSuccess(out.toString());
}

// Splits into lines that RETAIN their trailing newline (each piece includes its
// own '\n'), so re-joining reproduces the original exactly. A final unterminated
// segment is emitted without a newline. Patch logic relies on this round-trip.
List<String> _splitLines(String s) {
  if (s.isEmpty) return <String>[];
  final List<String> out = <String>[];
  int start = 0;
  // ignore: saropa_lints/prefer_asmap_over_indexed_iteration -- s is a String, which has no asMap()
  for (int i = 0; i < s.length; i++) {
    // Cut just past each newline so the delimiter stays attached to its line.
    if (s[i] == '\n') {
      out.add(s.substringSafe(start, i + 1));
      start = i + 1;
    }
  }
  // Trailing text with no final newline becomes the last (newline-less) line.
  if (start < s.length) out.add(s.substringSafe(start));
  return out;
}

// Same newline-retaining split as _splitLines, used when turning a patch op's
// text back into lines (kept separate for call-site clarity in the patch code).
List<String> _opToLines(String text) {
  if (text.isEmpty) return <String>[];
  final List<String> out = <String>[];
  int start = 0;
  // ignore: saropa_lints/prefer_asmap_over_indexed_iteration -- text is a String, which has no asMap()
  for (int i = 0; i < text.length; i++) {
    // Cut just past each newline so the delimiter stays attached to its line.
    if (text[i] == '\n') {
      out.add(text.substringSafe(start, i + 1));
      start = i + 1;
    }
  }
  // Trailing text without a final newline becomes the last line.
  if (start < text.length) out.add(text.substringSafe(start));
  return out;
}
