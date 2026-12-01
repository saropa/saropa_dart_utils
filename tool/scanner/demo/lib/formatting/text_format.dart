/// Text formatting helpers for the demo app.
library;

/// Title-cases the first letter of [s].
String titleCase(String s) {
  // DEMO: expect string.capitalize
  return s[0].toUpperCase() + s.substring(1);
}

/// True if [haystack] mentions [needle], ignoring case.
bool mentions(String haystack, String needle) {
  // DEMO: expect string.containsIgnoreCase
  return haystack.toLowerCase().contains(needle.toLowerCase());
}

/// Makes sure a path starts with a slash.
String asRoute(String path) {
  // DEMO: expect string.ensurePrefix
  return path.startsWith('/') ? path : '/' + path;
}

/// Makes sure a folder ends with a slash.
String asFolder(String path) {
  // DEMO: expect string.ensureSuffix
  return path.endsWith('/') ? path : path + '/';
}

/// Strips dashes from a phone number.
String stripDashes(String phone) {
  // DEMO: expect string.removeAll
  return phone.replaceAll('-', '');
}

/// Counts spaces separated tokens.
int tokenCount(String sentence) {
  // DEMO: expect string.wordCount
  return sentence.split(' ').length;
}

/// NEGATIVE cases: look similar, behave differently, must not be flagged.
class TextNegatives {
  /// Only one side is lowered: different semantics from containsIgnoreCase.
  static bool loweredHaystackOnly(String haystack, String needle) {
    // DEMO: negative
    return haystack.toLowerCase().contains(needle);
  }

  /// Suffix appended when the prefix is present: not ensurePrefix.
  static String oddAffix(String value, String marker) {
    // DEMO: negative
    return value.startsWith(marker) ? value + marker : value;
  }

  /// Replaces with a non-empty string, so it is not removeAll.
  static String maskDashes(String phone) {
    // DEMO: negative
    return phone.replaceAll('-', '*');
  }
}
