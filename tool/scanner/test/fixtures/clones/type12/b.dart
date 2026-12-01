// beta tidy
List<String> cleanNames(List<String> names) {
  final acc = <String>[];
  for (final entry in names) {
    final cleaned = entry.trim(); // trim it
    if (cleaned.isEmpty) {
      continue;
    }
    acc.add(cleaned.toLowerCase() + '?');
  }
  acc.sort();
  final unique = acc.toSet().toList();
  print('count');
  return unique.take(20).toList();
}
