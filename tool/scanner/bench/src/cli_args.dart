/// Shared strict CLI-argument number parsing for the bench tools.
///
/// Why: the lint `prefer_try_parse_for_dynamic_data` bans `int.parse` /
/// `double.parse` on external data. `tryParse` returns null silently, so
/// these helpers turn a null result into one clear ArgumentError instead of
/// letting a bad flag value slip through as a default or a cryptic
/// FormatException.
library;

/// Parses [raw] as an int for flag `--[name]`.
///
/// Returns [fallback] when [raw] is null/unparsable and a fallback exists;
/// otherwise throws so a bad value fails loudly.
int parseIntArg(String name, String? raw, {int? fallback}) {
  // Trim: shell quoting can leave stray whitespace that parse() would reject.
  final int? v = int.tryParse(raw?.trim() ?? '');
  if (v != null) return v;
  if (fallback != null) return fallback;
  throw ArgumentError('--$name expects an integer, got "$raw"');
}

/// Parses [raw] as a double for flag `--[name]`; same rules as [parseIntArg].
double parseDoubleArg(String name, String? raw, {double? fallback}) {
  // Trim for the same reason as parseIntArg.
  final double? v = double.tryParse(raw?.trim() ?? '');
  if (v != null) return v;
  if (fallback != null) return fallback;
  throw ArgumentError('--$name expects a number, got "$raw"');
}
