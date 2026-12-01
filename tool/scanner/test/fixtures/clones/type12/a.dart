// alpha tidy
List<String> tidyOne(List<String> input) {
  final acc = <String>[];
  for (final entry in input) {
    final cleaned = entry.trim(); // trim it
    if (cleaned.isEmpty) {
      continue;
    }
    acc.add(cleaned.toLowerCase() + '!');
  }
  acc.sort();
  final unique = acc.toSet().toList();
  print('count');
  return unique.take(10).toList();
}
