/// Map helpers.
library;

/// Reverse lookup table.
Map<int, String> reverse(Map<String, int> m) {
  // DEMO: expect map.invert
  return m.map((k, v) => MapEntry(v, k));
}

/// NEGATIVE: keeps keys, only transforms values: not an inversion.
Map<String, String> stringify(Map<String, int> m) {
  // DEMO: negative
  return m.map((k, v) => MapEntry(k, '$v'));
}
