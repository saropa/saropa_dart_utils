// gamma tidy
List<String> normalizeAll(List<String> values) {
  final acc = <String>[];
  for (final entry in values) {
    final cleaned = entry.trim(); // trim it
    if (cleaned.isEmpty) {
      continue;
    }
    acc.add(cleaned.toLowerCase() + '#');
  }
  acc.sort();
  final unique = acc.toSet().toList();
  print('count');
  return unique.take(30).toList();
}
