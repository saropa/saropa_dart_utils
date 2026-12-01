/// Map helpers.
library;

/// Reverse lookup table.
Map<int, String> reverse(Map<String, int> m) {
  // DEMO: expect map.invert
  return m.map((k, v) => MapEntry(v, k));
}

/// Keeps keys, only transforms values: mapValues, not an inversion.
Map<String, String> stringify(Map<String, int> m) {
  // DEMO: expect map.mapValues
  return m.map((k, v) => MapEntry(k, '$v'));
}

/// NEGATIVE: transforms keys and values together: neither invert, mapKeys nor mapValues.
Map<String, int> shiftAll(Map<String, int> m) {
  // DEMO: negative
  return m.map((k, v) => MapEntry('$k!', v + 1));
}
