String labelA(Map<String, int> counts, String key) {
  return counts.containsKey(key) && counts[key]! > 0
      ? 'present-${counts[key]}'
      : 'absent';
}
