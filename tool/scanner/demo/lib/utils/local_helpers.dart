/// Project-local helpers.
library;

/// DEMO: redundant-helper. This reimplements a util (string capitalize).
/// `saropa_scan` reverse-suggest / redundant-helper analysis should point at
/// StringCaseExtensions.capitalize.
String upperFirst(String s) {
  if (s.isEmpty) return s;
  // DEMO: expect string.capitalize
  return s[0].toUpperCase() + s.substring(1);
}

/// DEMO: redundant-helper. Reimplements DateTimeMoreExtensions.isSameDay.
bool isSameCalendarDay(DateTime a, DateTime b) {
  // DEMO: expect datetime.isSameDay
  return a.year == b.year && a.month == b.month && a.day == b.day;
}
