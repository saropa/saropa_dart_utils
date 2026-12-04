import 'package:saropa_dart_utils/datetime/date_time_bounds_extensions.dart';
import 'package:saropa_dart_utils/datetime/date_time_extensions.dart';

/// Business days between two dates (excludes weekends; no holiday support).
///
/// [start] and [end] are date-only (time ignored). Count is exclusive of [end].
/// Audited: 2026-06-12 11:26 EDT
int businessDaysBetween(DateTime start, DateTime end) {
  final DateTime s = DateTime(start.year, start.month, start.day);
  final DateTime e = DateTime(end.year, end.month, end.day);
  if (!s.isBefore(e)) return 0;
  int count = 0;
  DateTime d = s;
  while (d.isBefore(e)) {
    if (!d.isWeekend) count++;
    d = DateTime(d.year, d.month, d.day + 1);
  }
  return count;
}

/// Adds [n] business days to [date] (skips weekends). Negative [n] goes backward.
/// Audited: 2026-06-12 11:26 EDT
DateTime addBusinessDays(DateTime date, int n) {
  // Zero offset is a no-op: return the original (with its time-of-day intact)
  // rather than the date-only normalization the loop would otherwise impose.
  if (n == 0) return date;
  // Sign of n picks the direction; its magnitude is the business-day count.
  int remaining = n.abs();
  DateTime current = DateTime(date.year, date.month, date.day);
  // One calendar day per iteration, so weekend days are passed over without
  // consuming the count. Bug fix: rebuilding `day - 1` looped forever (or
  // recounted a day) where a zone skipped a whole date, such as Pacific/Apia on
  // Dec 30, 2011; prevDay steps over it. Both helpers return midnight.
  while (remaining > 0) {
    current = n > 0 ? current.nextDay() : current.prevDay();
    if (!current.isWeekend) remaining--;
  }
  return current;
}
