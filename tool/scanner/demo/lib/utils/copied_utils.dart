/// Hand-written copies of saropa_dart_utils members. Besides the catalog rule
/// below, the library match (libmatch) finds the second one on its own: the
/// hand-written catalog has no rule for `distinctBy`.
String removeHtmlComments(String html) {
  // DEMO: expect string.removeAll
  return html.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
}

List<T> uniqueBy<T, K>(Iterable<T> items, K Function(T) keyOf) {
  // DEMO: expect lib.iterable.distinctBy
  final Set<K> seen = <K>{};
  final List<T> result = <T>[];
  for (final T element in items) {
    final K key = keyOf(element);
    if (seen.add(key)) result.add(element);
  }
  return result;
}
