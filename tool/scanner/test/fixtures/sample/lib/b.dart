// saropa_scan:ignore-file datetime.isSameDay
bool same(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String x(String? n) {
  return n ?? ''; // saropa_scan:ignore string.orEmpty
}
