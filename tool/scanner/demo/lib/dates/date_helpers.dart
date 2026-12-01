/// Date helpers.
library;

/// Midnight of [d].
DateTime midnight(DateTime d) {
  // DEMO: expect datetime.startOfDay
  return DateTime(d.year, d.month, d.day);
}

/// Saturday or Sunday.
bool onWeekend(DateTime d) {
  // DEMO: expect datetime.isWeekend
  return d.weekday == DateTime.saturday || d.weekday == DateTime.sunday;
}

/// Tomorrow at the same time.
DateTime inDays(DateTime d, int n) {
  // DEMO: expect datetime.addDays
  return d.add(Duration(days: n));
}

/// A few hours later.
DateTime inHours(DateTime d, int n) {
  // DEMO: expect datetime.addHours
  return d.add(Duration(hours: n));
}

/// The same day, regardless of time.
bool sameDay(DateTime a, DateTime b) {
  // DEMO: expect datetime.isSameDay
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

/// NEGATIVE: month granularity, not isSameDay.
bool sameMonth(DateTime a, DateTime b) {
  // DEMO: negative
  return a.year == b.year && a.month == b.month;
}

/// NEGATIVE: noon of the same day, not startOfDay.
DateTime noonOf(DateTime d) {
  // DEMO: negative
  return DateTime(d.year, d.month, d.day, 12);
}

/// NEGATIVE: friday/saturday weekend (a regional rule), not isWeekend.
bool regionalWeekend(DateTime d) {
  // DEMO: negative
  return d.weekday == DateTime.friday || d.weekday == DateTime.saturday;
}
