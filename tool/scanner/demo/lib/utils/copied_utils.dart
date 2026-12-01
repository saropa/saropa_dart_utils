/// Hand-written copies of saropa_dart_utils members. The hand-written catalog
/// has no rule for these: only the library match (libmatch) finds them.
String removeHtmlComments(String html) {
  return html.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
}

List<T> uniqueBy<T, K>(Iterable<T> items, K Function(T) keyOf) {
  final Set<K> seen = <K>{};
  final List<T> result = <T>[];
  for (final T element in items) {
    final K key = keyOf(element);
    if (seen.add(key)) result.add(element);
  }
  return result;
}
