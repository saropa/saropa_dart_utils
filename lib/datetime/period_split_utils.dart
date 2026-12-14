/// Period splitting (by month/week) — roadmap #610.
library;

/// Splits [start]..[end] into consecutive months. Returns list of (monthStart, monthEnd).
///
/// Boundaries are built in the same kind as [start]: UTC input yields UTC
/// boundaries, local input yields local ones.
///
/// Mixed kinds: [start]'s kind wins. When [end] is the other kind it is first
/// converted to the same instant in [start]'s kind (`toUtc()` / `toLocal()`),
/// so every value in the result shares one kind and months are judged in
/// [start]'s calendar. Example: a UTC [start] with a local [end] of
/// Jan 31 23:00 in US Eastern (Feb 1 04:00Z) yields a February segment.
/// Audited: 2026-06-12 11:26 EDT
List<(DateTime, DateTime)> splitByMonth(DateTime start, DateTime end) {
  // Defined mixed-kind behavior: an end of the other kind used to leak into the
  // last segment unconverted, with its month read from its own-zone fields.
  final DateTime sameKindEnd = start.isUtc ? end.toUtc() : end.toLocal();
  return _splitSameKind(start, sameKindEnd);
}

/// [splitByMonth] for an [end] already in [start]'s kind (UTC or local).
List<(DateTime, DateTime)> _splitSameKind(DateTime start, DateTime end) {
  final List<(DateTime, DateTime)> out = <(DateTime, DateTime)>[];
  // Bug fix: these used the local DateTime constructor, so UTC input produced
  // local month boundaries next to the caller's UTC end in the same result.
  final bool isUtc = start.isUtc;
  DateTime cur = _monthStart(isUtc, start.year, start.month);
  final DateTime endMonth = _monthStart(isUtc, end.year, end.month);
  while (cur.isBefore(endMonth) || cur.isAtSameMomentAs(endMonth)) {
    final DateTime next = _monthStart(isUtc, cur.year, cur.month + 1);
    // Last day of the current month, built from calendar fields at midnight.
    // NOT `next.subtract(Duration(days: 1))` (a fixed 24h step on a LOCAL
    // DateTime drifts off midnight across DST) and NOT
    // `next.addCalendarDays(-1)`: where a DST change skips midnight on the 1st
    // (e.g. America/Asuncion, Oct 1, 2023) `next` is 01:00 and that hour would
    // be carried onto the month end.
    final DateTime monthEnd = _monthEnd(isUtc, cur.year, cur.month);
    final DateTime segmentEnd = next.isAfter(end) ? end : monthEnd;
    if (cur.isBefore(end) || cur.isAtSameMomentAs(end)) {
      out.add((cur, segmentEnd.isBefore(cur) ? cur : segmentEnd));
    }
    cur = next;
  }
  return out;
}

/// The 1st of [month] in [year] at midnight, UTC when [isUtc] else local.
/// A [month] of 13 rolls to January of the next year (DateTime normalization).
DateTime _monthStart(bool isUtc, int year, int month) {
  // Branch on the kind so UTC input never silently becomes local.
  // Both constructors below are validated by construction: rollover is the
  // documented behavior, so the suppression is targeted, not a missed check.
  if (isUtc) {
    // ignore: saropa_lints/avoid_datetime_constructor, saropa_lints/avoid_datetime_constructor_unvalidated -- intentional rollover: month + 1 == 13 from the caller normalizes to January of the next year; the omitted day (1) exists in every month
    return DateTime.utc(year, month);
  }
  // ignore: saropa_lints/avoid_datetime_constructor, saropa_lints/avoid_datetime_constructor_unvalidated -- intentional rollover: month + 1 == 13 from the caller normalizes to January of the next year; the omitted day (1) exists in every month
  return DateTime(year, month);
}

/// Midnight on the last day of [month] in [year], UTC when [isUtc] else local.
DateTime _monthEnd(bool isUtc, int year, int month) {
  // Day 0 of the next month is this month's last day (DateTime normalization),
  // so no days-in-month table or leap-year check is needed.
  if (isUtc) {
    // ignore: saropa_lints/avoid_datetime_constructor, saropa_lints/avoid_datetime_constructor_unvalidated -- intentional rollover: day 0 of month + 1 normalizes to the last day of month (and month 13 to January of the next year)
    return DateTime.utc(year, month + 1, 0);
  }
  // ignore: saropa_lints/avoid_datetime_constructor, saropa_lints/avoid_datetime_constructor_unvalidated -- intentional rollover: day 0 of month + 1 normalizes to the last day of month (and month 13 to January of the next year)
  return DateTime(year, month + 1, 0);
}
