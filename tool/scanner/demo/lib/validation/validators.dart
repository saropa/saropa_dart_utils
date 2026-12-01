/// Input validators.
library;

/// True when [s] parses as a number.
bool looksNumeric(String s) {
  // DEMO: expect string.isNumeric
  return double.tryParse(s) != null;
}

/// True when [s] reads the same backwards.
bool isMirror(String s) {
  // DEMO: expect string.isPalindrome
  return s == s.split('').reversed.join();
}

/// Non-empty or null.
List<String>? noneIfEmpty(List<String> xs) {
  // DEMO: expect list.nullIfEmpty
  return xs.isNotEmpty ? xs : null;
}

/// Required field check; deliberately written the long way.
String? requireName(String? name) {
  // saropa_scan:ignore string.orEmpty
  final n = name ?? ''; // DEMO: suppressed
  return n.isEmpty ? 'Name required' : null;
}

/// NEGATIVE: tryParse of int is a different check than isNumeric (no decimals).
bool looksInteger(String s) {
  // DEMO: negative
  return int.tryParse(s) != null;
}
