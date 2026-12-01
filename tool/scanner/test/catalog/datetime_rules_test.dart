// Per-rule fixtures for the datetime/duration catalog (assets/catalog/seeds_datetime.json).
//
// Every rule has a positive fixture (must be found, with the expected fix text,
// safety tier and import) and a near-miss negative fixture (must not be found).
// Each rule runs in isolation so higher-confidence rules cannot mask it. The
// fixed code must parse, and the util named by the rule must exist in the
// import file under ../../lib.
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

typedef _Case = (
  String id,
  String pattern,
  String pos,
  String fixed,
  String neg,
);

const List<_Case> _cases = <_Case>[
  (
    r'''datetime.isSameDay''',
    r'''$1.day == $2.day && $1.month == $2.month && $1.year == $2.year''',
    r'''a.day == b.day && a.month == b.month && a.year == b.year''',
    r'''a.isSameDay(b)''',
    r'''a.day == b.day && a.month == b.month && c.year == b.year''',
  ),
  (
    r'''datetime.isSameDay''',
    r'''DateTime($1.year, $1.month, $1.day) == DateTime($2.year, $2.month, $2.day)''',
    r'''DateTime(a.year, a.month, a.day) == DateTime(b.year, b.month, b.day)''',
    r'''a.isSameDay(b)''',
    r'''DateTime(a.year, a.month, a.day) == DateTime(b.year, b.month, c.day)''',
  ),
  (
    r'''datetime.isSameDay''',
    r'''DateTime($1.year, $1.month, $1.day).difference(DateTime($2.year, $2.month, $2.day)).inDays == 0''',
    r'''DateTime(a.year, a.month, a.day).difference(DateTime(b.year, b.month, b.day)).inDays == 0''',
    r'''a.isSameDay(b)''',
    r'''DateTime(a.year, a.month, a.day).difference(DateTime(b.year, b.month, b.day)).inDays == 1''',
  ),
  (
    r'''datetime.isSameDayMonth''',
    r'''$1.month == $2.month && $1.day == $2.day''',
    r'''a.month == b.month && a.day == b.day''',
    r'''a.isSameDayMonth(b)''',
    r'''a.month == b.month && a.day == c.day''',
  ),
  (
    r'''datetime.isToday''',
    r'''$1.year == DateTime.now().year && $1.month == DateTime.now().month && $1.day == DateTime.now().day''',
    r'''d.year == DateTime.now().year && d.month == DateTime.now().month && d.day == DateTime.now().day''',
    r'''d.isToday()''',
    r'''d.year == DateTime.now().year && d.month == DateTime.now().month && d.day == 1''',
  ),
  (
    r'''datetime.isToday''',
    r'''DateTime.now().year == $1.year && DateTime.now().month == $1.month && DateTime.now().day == $1.day''',
    r'''DateTime.now().year == d.year && DateTime.now().month == d.month && DateTime.now().day == d.day''',
    r'''d.isToday()''',
    r'''DateTime.now().year == d.year && DateTime.now().month == d.month && DateTime.now().day == e.day''',
  ),
  (
    r'''datetime.isToday''',
    r'''$1.isSameDay(DateTime.now())''',
    r'''d.isSameDay(DateTime.now())''',
    r'''d.isToday()''',
    r'''d.isSameDay(DateTime.utc(2020))''',
  ),
  (
    r'''datetime.isToday''',
    r'''$1.isSameDateOnly(DateTime.now())''',
    r'''d.isSameDateOnly(DateTime.now())''',
    r'''d.isToday()''',
    r'''d.isSameDateOnly(e)''',
  ),
  (
    r'''datetime.isToday''',
    r'''DateTime.now().difference($1).inDays == 0''',
    r'''DateTime.now().difference(d).inDays == 0''',
    r'''d.isToday()''',
    r'''DateTime.now().difference(d).inDays == 2''',
  ),
  (
    r'''datetime.isYesterday''',
    r'''$1.isSameDay(DateTime.now().subtract(const Duration(days: 1)))''',
    r'''d.isSameDay(DateTime.now().subtract(const Duration(days: 1)))''',
    r'''d.isYesterday()''',
    r'''d.isSameDay(DateTime.now().subtract(const Duration(days: 2)))''',
  ),
  (
    r'''datetime.isYesterday''',
    r'''$1.isSameDay(DateTime.now().subtract(Duration(days: 1)))''',
    r'''d.isSameDay(DateTime.now().subtract(Duration(days: 1)))''',
    r'''d.isYesterday()''',
    r'''d.isSameDay(DateTime.now().add(Duration(days: 1)))''',
  ),
  (
    r'''datetime.isYesterday''',
    r'''DateTime.now().difference($1).inDays == 1''',
    r'''DateTime.now().difference(d).inDays == 1''',
    r'''d.isYesterday()''',
    r'''DateTime.now().difference(d).inDays == 3''',
  ),
  (
    r'''datetime.isTomorrow''',
    r'''$1.isSameDay(DateTime.now().add(const Duration(days: 1)))''',
    r'''d.isSameDay(DateTime.now().add(const Duration(days: 1)))''',
    r'''d.isTomorrow()''',
    r'''d.isSameDay(DateTime.now().add(const Duration(days: 2)))''',
  ),
  (
    r'''datetime.isTomorrow''',
    r'''$1.isSameDay(DateTime.now().add(Duration(days: 1)))''',
    r'''d.isSameDay(DateTime.now().add(Duration(days: 1)))''',
    r'''d.isTomorrow()''',
    r'''d.isSameDay(DateTime.now().subtract(Duration(days: 1)))''',
  ),
  (
    r'''datetime.isOlderThanToday''',
    r'''$1.isBefore(DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day))''',
    r'''d.isBefore(DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day))''',
    r'''d.isOlderThanToday()''',
    r'''d.isBefore(DateTime(DateTime.now().year, DateTime.now().month, 1))''',
  ),
  (
    r'''datetime.isAfterNow''',
    r'''$1.isAfter(DateTime.now())''',
    r'''d.isAfter(DateTime.now())''',
    r'''d.isAfterNow()''',
    r'''d.isAfter(e)''',
  ),
  (
    r'''datetime.isAfterNow''',
    r'''DateTime.now().isBefore($1)''',
    r'''DateTime.now().isBefore(d)''',
    r'''d.isAfterNow()''',
    r'''e.isBefore(d)''',
  ),
  (
    r'''datetime.isBeforeNow''',
    r'''$1.isBefore(DateTime.now())''',
    r'''d.isBefore(DateTime.now())''',
    r'''d.isBeforeNow()''',
    r'''d.isBefore(e)''',
  ),
  (
    r'''datetime.isBeforeNow''',
    r'''DateTime.now().isAfter($1)''',
    r'''DateTime.now().isAfter(d)''',
    r'''d.isBeforeNow()''',
    r'''e.isAfter(d)''',
  ),
  (
    r'''datetime.isYearCurrent''',
    r'''$1.year == DateTime.now().year''',
    r'''d.year == DateTime.now().year''',
    r'''d.isYearCurrent()''',
    r'''d.year == DateTime.now().month''',
  ),
  (
    r'''datetime.isYearCurrent''',
    r'''DateTime.now().year == $1.year''',
    r'''DateTime.now().year == d.year''',
    r'''d.isYearCurrent()''',
    r'''DateTime.now().month == d.year''',
  ),
  (
    r'''datetime.isBetween''',
    r'''($1.isAfter($2) || $1.isAtSameMomentAs($2)) && ($1.isBefore($3) || $1.isAtSameMomentAs($3))''',
    r'''(d.isAfter(s) || d.isAtSameMomentAs(s)) && (d.isBefore(e) || d.isAtSameMomentAs(e))''',
    r'''d.isBetween(s, e)''',
    r'''(d.isAfter(s) || d.isAtSameMomentAs(s)) && (x.isBefore(e) || x.isAtSameMomentAs(e))''',
  ),
  (
    r'''datetime.isBetween''',
    r'''!$1.isBefore($2) && !$1.isAfter($3)''',
    r'''!d.isBefore(s) && !d.isAfter(e)''',
    r'''d.isBetween(s, e)''',
    r'''!d.isBefore(s) && !x.isAfter(e)''',
  ),
  (
    r'''datetime.isBetween''',
    r'''$1.isAfter($2) && $1.isBefore($3)''',
    r'''d.isAfter(s) && d.isBefore(e)''',
    r'''d.isBetween(s, e, isInclusive: false)''',
    r'''d.isAfter(s) && x.isBefore(e)''',
  ),
  (
    r'''datetime.isSameDateOrAfter''',
    r'''!DateTime($1.year, $1.month, $1.day).isBefore(DateTime($2.year, $2.month, $2.day))''',
    r'''!DateTime(a.year, a.month, a.day).isBefore(DateTime(b.year, b.month, b.day))''',
    r'''a.isSameDateOrAfter(b)''',
    r'''!DateTime(a.year, a.month, a.day).isAfter(DateTime(b.year, b.month, b.day))''',
  ),
  (
    r'''datetime.isSameDateOrBefore''',
    r'''!DateTime($1.year, $1.month, $1.day).isAfter(DateTime($2.year, $2.month, $2.day))''',
    r'''!DateTime(a.year, a.month, a.day).isAfter(DateTime(b.year, b.month, b.day))''',
    r'''a.isSameDateOrBefore(b)''',
    r'''!DateTime(a.year, a.month, a.day).isBefore(DateTime(b.year, b.month, b.day))''',
  ),
  (
    r'''datetime.isDateAfterToday''',
    r'''DateTime($1.year, $1.month, $1.day).isAfter(DateTime($2.year, $2.month, $2.day))''',
    r'''DateTime(a.year, a.month, a.day).isAfter(DateTime(n.year, n.month, n.day))''',
    r'''a.isDateAfterToday(now: n)''',
    r'''DateTime(a.year, a.month, a.day).isBefore(DateTime(n.year, n.month, n.day))''',
  ),
  (
    r'''datetime.isBeforeNullable''',
    r'''$2 != null && $1.isBefore($2)''',
    r'''b != null && a.isBefore(b)''',
    r'''a.isBeforeNullable(b)''',
    r'''b != null && a.isBefore(c)''',
  ),
  (
    r'''datetime.isAfterNullable''',
    r'''$2 != null && $1.isAfter($2)''',
    r'''b != null && a.isAfter(b)''',
    r'''a.isAfterNullable(b)''',
    r'''b != null && a.isAfter(c)''',
  ),
  (
    r'''datetime.isMidnight''',
    r'''$1.hour == 0 && $1.minute == 0 && $1.second == 0 && $1.millisecond == 0 && $1.microsecond == 0''',
    r'''d.hour == 0 && d.minute == 0 && d.second == 0 && d.millisecond == 0 && d.microsecond == 0''',
    r'''d.isMidnight''',
    r'''d.hour == 0 && d.minute == 0 && d.second == 0 && d.millisecond == 0 && e.microsecond == 0''',
  ),
  (
    r'''datetime.isMidnight''',
    r'''$1.hour == 0 && $1.minute == 0 && $1.second == 0''',
    r'''d.hour == 0 && d.minute == 0 && d.second == 0''',
    r'''d.isMidnight''',
    r'''d.hour == 0 && d.minute == 0 && e.second == 0''',
  ),
  (
    r'''datetime.isMidnight''',
    r'''$1 == DateTime($1.year, $1.month, $1.day)''',
    r'''d == DateTime(d.year, d.month, d.day)''',
    r'''d.isMidnight''',
    r'''d == DateTime(e.year, d.month, d.day)''',
  ),
  (
    r'''datetime.isMorning''',
    r'''$1.hour >= 5 && $1.hour < 12''',
    r'''d.hour >= 5 && d.hour < 12''',
    r'''d.isMorning''',
    r'''d.hour >= 6 && d.hour < 12''',
  ),
  (
    r'''datetime.isAfternoon''',
    r'''$1.hour >= 12 && $1.hour < 17''',
    r'''d.hour >= 12 && d.hour < 17''',
    r'''d.isAfternoon''',
    r'''d.hour >= 12 && d.hour < 18''',
  ),
  (
    r'''datetime.isEvening''',
    r'''$1.hour >= 17 || $1.hour < 5''',
    r'''d.hour >= 17 || d.hour < 5''',
    r'''d.isEvening''',
    r'''d.hour >= 18 || d.hour < 5''',
  ),
  (
    r'''datetime.isWithinLastDays''',
    r'''!$1.isBefore(DateTime($2.year, $2.month, $2.day - $3)) && !$1.isAfter($2)''',
    r'''!d.isBefore(DateTime(now.year, now.month, now.day - 7)) && !d.isAfter(now)''',
    r'''d.isWithinLastDays(7, now)''',
    r'''!d.isBefore(DateTime(now.year, now.month, now.day - 7)) && !d.isAfter(other)''',
  ),
  (
    r'''datetime.isWithinLastHours''',
    r'''!$1.isBefore($2.subtract(Duration(hours: $3))) && !$1.isAfter($2)''',
    r'''!d.isBefore(now.subtract(Duration(hours: 6))) && !d.isAfter(now)''',
    r'''d.isWithinLastHours(6, now)''',
    r'''!d.isBefore(now.subtract(Duration(minutes: 6))) && !d.isAfter(now)''',
  ),
  (
    r'''datetime.isWeekend''',
    r'''$1.weekday > 5''',
    r'''d.weekday > 5''',
    r'''d.isWeekend''',
    r'''d.weekday > 4''',
  ),
  (
    r'''datetime.isWeekend''',
    r'''$1.weekday >= 6''',
    r'''d.weekday >= 6''',
    r'''d.isWeekend''',
    r'''d.weekday >= 5''',
  ),
  (
    r'''datetime.isWeekend''',
    r'''$1.weekday > DateTime.friday''',
    r'''d.weekday > DateTime.friday''',
    r'''d.isWeekend''',
    r'''d.weekday > DateTime.thursday''',
  ),
  (
    r'''datetime.isWeekend''',
    r'''$1.weekday >= DateTime.saturday''',
    r'''d.weekday >= DateTime.saturday''',
    r'''d.isWeekend''',
    r'''d.weekday >= DateTime.friday''',
  ),
  (
    r'''datetime.isWeekend''',
    r'''[DateTime.saturday, DateTime.sunday].contains($1.weekday)''',
    r'''[DateTime.saturday, DateTime.sunday].contains(d.weekday)''',
    r'''d.isWeekend''',
    r'''[DateTime.friday, DateTime.sunday].contains(d.weekday)''',
  ),
  (
    r'''datetime.isWeekend''',
    r'''const [DateTime.saturday, DateTime.sunday].contains($1.weekday)''',
    r'''const [DateTime.saturday, DateTime.sunday].contains(d.weekday)''',
    r'''d.isWeekend''',
    r'''const [DateTime.friday, DateTime.sunday].contains(d.weekday)''',
  ),
  (
    r'''datetime.isWeekend''',
    r'''[6, 7].contains($1.weekday)''',
    r'''[6, 7].contains(d.weekday)''',
    r'''d.isWeekend''',
    r'''[5, 7].contains(d.weekday)''',
  ),
  (
    r'''datetime.isWeekend''',
    r'''$1.weekday == DateTime.sunday || $1.weekday == DateTime.saturday''',
    r'''d.weekday == DateTime.sunday || d.weekday == DateTime.saturday''',
    r'''d.isWeekend''',
    r'''d.weekday == DateTime.sunday || e.weekday == DateTime.saturday''',
  ),
  (
    r'''datetime.isWeekend''',
    r'''$1.weekday == 6 || $1.weekday == 7''',
    r'''d.weekday == 6 || d.weekday == 7''',
    r'''d.isWeekend''',
    r'''d.weekday == 6 || d.weekday == 5''',
  ),
  (
    r'''datetime.isWeekend''',
    r'''!($1.weekday == DateTime.saturday || $1.weekday == DateTime.sunday)''',
    r'''!(d.weekday == DateTime.saturday || d.weekday == DateTime.sunday)''',
    r'''!d.isWeekend''',
    r'''!(d.weekday == DateTime.saturday || d.weekday == DateTime.monday)''',
  ),
  (
    r'''datetime.isWeekday''',
    r'''$1.weekday < 6''',
    r'''d.weekday < 6''',
    r'''!d.isWeekend''',
    r'''d.weekday < 5''',
  ),
  (
    r'''datetime.isWeekday''',
    r'''$1.weekday <= 5''',
    r'''d.weekday <= 5''',
    r'''!d.isWeekend''',
    r'''d.weekday <= 4''',
  ),
  (
    r'''datetime.isWeekday''',
    r'''$1.weekday <= DateTime.friday''',
    r'''d.weekday <= DateTime.friday''',
    r'''!d.isWeekend''',
    r'''d.weekday <= DateTime.thursday''',
  ),
  (
    r'''datetime.isWeekday''',
    r'''$1.weekday < DateTime.saturday''',
    r'''d.weekday < DateTime.saturday''',
    r'''!d.isWeekend''',
    r'''d.weekday < DateTime.friday''',
  ),
  (
    r'''datetime.mostRecentWeekday''',
    r'''DateTime($1.year, $1.month, $1.day - ($1.weekday - $2) % 7)''',
    r'''DateTime(d.year, d.month, d.day - (d.weekday - DateTime.monday) % 7)''',
    r'''d.mostRecentWeekday(DateTime.monday)''',
    r'''DateTime(d.year, d.month, d.day - (e.weekday - DateTime.monday) % 7)''',
  ),
  (
    r'''datetime.mostRecentSunday''',
    r'''DateTime($1.year, $1.month, $1.day - $1.weekday % 7)''',
    r'''DateTime(d.year, d.month, d.day - d.weekday % 7)''',
    r'''d.mostRecentSunday''',
    r'''DateTime(d.year, d.month, d.day - d.weekday % 6)''',
  ),
  (
    r'''datetime.mostRecentSunday''',
    r'''DateTime($1.year, $1.month, $1.day - ($1.weekday % 7))''',
    r'''DateTime(d.year, d.month, d.day - (d.weekday % 7))''',
    r'''d.mostRecentSunday''',
    r'''DateTime(d.year, d.month, d.day - (d.weekday % 6))''',
  ),
  (
    r'''datetime.startOfDay''',
    r'''DateTime($1.year, $1.month, $1.day, 0, 0, 0)''',
    r'''DateTime(d.year, d.month, d.day, 0, 0, 0)''',
    r'''d.startOfDay''',
    r'''DateTime(d.year, d.month, d.day, 0, 0, 1)''',
  ),
  (
    r'''datetime.startOfDay''',
    r'''DateTime($1.year, $1.month, $1.day, 0)''',
    r'''DateTime(d.year, d.month, d.day, 0)''',
    r'''d.startOfDay''',
    r'''DateTime(d.year, d.month, d.day, 1)''',
  ),
  (
    r'''datetime.endOfDay''',
    r'''DateTime($1.year, $1.month, $1.day, 23, 59, 59, 999, 999)''',
    r'''DateTime(d.year, d.month, d.day, 23, 59, 59, 999, 999)''',
    r'''d.endOfDay''',
    r'''DateTime(d.year, d.month, d.day, 23, 59, 59, 999, 0)''',
  ),
  (
    r'''datetime.endOfDay''',
    r'''DateTime($1.year, $1.month, $1.day, 23, 59, 59, 999)''',
    r'''DateTime(d.year, d.month, d.day, 23, 59, 59, 999)''',
    r'''d.endOfDay''',
    r'''DateTime(d.year, d.month, d.day, 23, 59, 58, 999)''',
  ),
  (
    r'''datetime.endOfDay''',
    r'''DateTime($1.year, $1.month, $1.day, 23, 59, 59)''',
    r'''DateTime(d.year, d.month, d.day, 23, 59, 59)''',
    r'''d.endOfDay''',
    r'''DateTime(d.year, d.month, d.day, 22, 59, 59)''',
  ),
  (
    r'''datetime.endOfDay''',
    r'''DateTime($1.year, $1.month, $1.day + 1).subtract(const Duration(microseconds: 1))''',
    r'''DateTime(d.year, d.month, d.day + 1).subtract(const Duration(microseconds: 1))''',
    r'''d.endOfDay''',
    r'''DateTime(d.year, d.month, d.day + 1).subtract(const Duration(microseconds: 2))''',
  ),
  (
    r'''datetime.startOfWeek''',
    r'''DateTime($1.year, $1.month, $1.day - ($1.weekday - 1))''',
    r'''DateTime(d.year, d.month, d.day - (d.weekday - 1))''',
    r'''d.startOfWeek()''',
    r'''DateTime(d.year, d.month, d.day - (d.weekday - 2))''',
  ),
  (
    r'''datetime.startOfWeek''',
    r'''DateTime($1.year, $1.month, $1.day - $1.weekday + 1)''',
    r'''DateTime(d.year, d.month, d.day - d.weekday + 1)''',
    r'''d.startOfWeek()''',
    r'''DateTime(d.year, d.month, d.day - d.weekday + 2)''',
  ),
  (
    r'''datetime.startOfMonth''',
    r'''DateTime($1.year, $1.month)''',
    r'''DateTime(d.year, d.month)''',
    r'''d.startOfMonth''',
    r'''DateTime(d.year, e.month)''',
  ),
  (
    r'''datetime.startOfMonth''',
    r'''DateTime($1.year, $1.month, 1)''',
    r'''DateTime(d.year, d.month, 1)''',
    r'''d.startOfMonth''',
    r'''DateTime(d.year, d.month, 2)''',
  ),
  (
    r'''datetime.endOfMonth''',
    r'''DateTime($1.year, $1.month + 1, 1).subtract(const Duration(microseconds: 1))''',
    r'''DateTime(d.year, d.month + 1, 1).subtract(const Duration(microseconds: 1))''',
    r'''d.endOfMonth''',
    r'''DateTime(d.year, d.month + 1, 1).subtract(const Duration(milliseconds: 1))''',
  ),
  (
    r'''datetime.startOfYear''',
    r'''DateTime($1.year)''',
    r'''DateTime(d.year)''',
    r'''d.startOfYear''',
    r'''DateTime(d.month)''',
  ),
  (
    r'''datetime.startOfYear''',
    r'''DateTime($1.year, 1, 1)''',
    r'''DateTime(d.year, 1, 1)''',
    r'''d.startOfYear''',
    r'''DateTime(d.year, 2, 1)''',
  ),
  (
    r'''datetime.startOfYear''',
    r'''DateTime($1.year, DateTime.january, 1)''',
    r'''DateTime(d.year, DateTime.january, 1)''',
    r'''d.startOfYear''',
    r'''DateTime(d.year, DateTime.june, 1)''',
  ),
  (
    r'''datetime.endOfYear''',
    r'''DateTime($1.year, 12, 31, 23, 59, 59, 999, 999)''',
    r'''DateTime(d.year, 12, 31, 23, 59, 59, 999, 999)''',
    r'''d.endOfYear''',
    r'''DateTime(d.year, 11, 30, 23, 59, 59, 999, 999)''',
  ),
  (
    r'''datetime.yearEnd''',
    r'''DateTime($1.year, 12, 31)''',
    r'''DateTime(d.year, 12, 31)''',
    r'''d.yearEnd''',
    r'''DateTime(d.year, 12, 30)''',
  ),
  (
    r'''datetime.startOfQuarter''',
    r'''DateTime($1.year, (($1.month - 1) ~/ 3) * 3 + 1)''',
    r'''DateTime(d.year, ((d.month - 1) ~/ 3) * 3 + 1)''',
    r'''d.startOfQuarter''',
    r'''DateTime(d.year, ((d.month - 1) ~/ 4) * 3 + 1)''',
  ),
  (
    r'''datetime.quarter''',
    r'''($1.month - 1) ~/ 3 + 1''',
    r'''(d.month - 1) ~/ 3 + 1''',
    r'''d.quarter''',
    r'''(d.month - 1) ~/ 4 + 1''',
  ),
  (
    r'''datetime.quarter''',
    r'''($1.month / 3).ceil()''',
    r'''(d.month / 3).ceil()''',
    r'''d.quarter''',
    r'''(d.month / 4).ceil()''',
  ),
  (
    r'''datetime.quarter''',
    r'''(($1.month - 1) / 3).floor() + 1''',
    r'''((d.month - 1) / 3).floor() + 1''',
    r'''d.quarter''',
    r'''((d.month - 1) / 3).floor() + 2''',
  ),
  (
    r'''datetime.toAnnualDate''',
    r'''DateTime(0, $1.month, $1.day)''',
    r'''DateTime(0, d.month, d.day)''',
    r'''d.toAnnualDate''',
    r'''DateTime(1, d.month, d.day)''',
  ),
  (
    r'''datetime.sameTimeOn''',
    r'''DateTime($1.year, $1.month, $1.day, $2.hour, $2.minute, $2.second, $2.millisecond, $2.microsecond)''',
    r'''DateTime(a.year, a.month, a.day, b.hour, b.minute, b.second, b.millisecond, b.microsecond)''',
    r'''a.sameTimeOn(b)''',
    r'''DateTime(a.year, a.month, a.day, b.hour, b.minute, b.second, b.millisecond, a.microsecond)''',
  ),
  (
    r'''datetime.sameTimeOn''',
    r'''DateTime($1.year, $1.month, $1.day, $2.hour, $2.minute)''',
    r'''DateTime(a.year, a.month, a.day, b.hour, b.minute)''',
    r'''a.sameTimeOn(b)''',
    r'''DateTime(a.year, a.month, a.day, b.hour, a.minute)''',
  ),
  (
    r'''datetime.toDateInYear''',
    r'''DateTime($2, $1.month, $1.day, $1.hour, $1.minute, $1.second, $1.millisecond, $1.microsecond)''',
    r'''DateTime(y, d.month, d.day, d.hour, d.minute, d.second, d.millisecond, d.microsecond)''',
    r'''d.toDateInYear(y)''',
    r'''DateTime(y, d.month, d.day, d.hour, d.minute, d.second, d.millisecond, e.microsecond)''',
  ),
  (
    r'''datetime.addDays''',
    r'''$1.add(const Duration(days: $2))''',
    r'''d.add(const Duration(days: 3))''',
    r'''d.addDays(3)''',
    r'''d.add(const Duration(hours: 3))''',
  ),
  (
    r'''datetime.addDays''',
    r'''$1.add(Duration(days: $A))''',
    r'''d.add(Duration(days: 7 * n))''',
    r'''d.addDays(7 * n)''',
    r'''d.add(Duration(hours: 7 * n))''',
  ),
  (
    r'''datetime.subtractDays''',
    r'''$1.subtract(Duration(days: $A))''',
    r'''d.subtract(Duration(days: n))''',
    r'''d.subtractDays(n)''',
    r'''d.subtract(Duration(hours: n))''',
  ),
  (
    r'''datetime.subtractDays''',
    r'''$1.subtract(const Duration(days: $2))''',
    r'''d.subtract(const Duration(days: 3))''',
    r'''d.subtractDays(3)''',
    r'''d.subtract(const Duration(hours: 3))''',
  ),
  (
    r'''datetime.subtractHours''',
    r'''$1.subtract(Duration(hours: $A))''',
    r'''d.subtract(Duration(hours: n))''',
    r'''d.subtractHours(n)''',
    r'''d.subtract(Duration(minutes: n))''',
  ),
  (
    r'''datetime.subtractMinutes''',
    r'''$1.subtract(Duration(minutes: $A))''',
    r'''d.subtract(Duration(minutes: n))''',
    r'''d.subtractMinutes(n)''',
    r'''d.subtract(Duration(seconds: n))''',
  ),
  (
    r'''datetime.addMonths''',
    r'''DateTime($1.year, $1.month + $2, $1.day)''',
    r'''DateTime(d.year, d.month + n, d.day)''',
    r'''d.addMonths(n)''',
    r'''DateTime(d.year, d.month + n, e.day)''',
  ),
  (
    r'''datetime.addMonths''',
    r'''$1.add(Duration(days: 30 * $2))''',
    r'''d.add(Duration(days: 30 * n))''',
    r'''d.addMonths(n)''',
    r'''d.add(Duration(days: 31 * n))''',
  ),
  (
    r'''datetime.addYears''',
    r'''DateTime($1.year + $2, $1.month, $1.day)''',
    r'''DateTime(d.year + n, d.month, d.day)''',
    r'''d.addYears(n)''',
    r'''DateTime(d.year + n, d.month + 1, d.day)''',
  ),
  (
    r'''datetime.addYears''',
    r'''$1.add(Duration(days: 365 * $2))''',
    r'''d.add(Duration(days: 365 * n))''',
    r'''d.addYears(n)''',
    r'''d.add(Duration(days: 364 * n))''',
  ),
  (
    r'''datetime.addDays''',
    r'''DateTime($1.year, $1.month, $1.day + $2)''',
    r'''DateTime(d.year, d.month, d.day + n)''',
    r'''d.addDays(n)''',
    r'''DateTime(d.year, d.month, e.day + n)''',
  ),
  (
    r'''datetime.subtractDays''',
    r'''DateTime($1.year, $1.month, $1.day - $2)''',
    r'''DateTime(d.year, d.month, d.day - n)''',
    r'''d.subtractDays(n)''',
    r'''DateTime(d.year, d.month, e.day - n)''',
  ),
  (
    r'''datetime.subtractMonths''',
    r'''DateTime($1.year, $1.month - $2, $1.day)''',
    r'''DateTime(d.year, d.month - n, d.day)''',
    r'''d.subtractMonths(n)''',
    r'''DateTime(d.year, d.month - n, e.day)''',
  ),
  (
    r'''datetime.subtractYears''',
    r'''DateTime($1.year - $2, $1.month, $1.day)''',
    r'''DateTime(d.year - n, d.month, d.day)''',
    r'''d.subtractYears(n)''',
    r'''DateTime(d.year - n, d.month, e.day)''',
  ),
  (
    r'''datetime.firstDayNextMonth''',
    r'''DateTime($1.year, $1.month + 1, 1)''',
    r'''DateTime(d.year, d.month + 1, 1)''',
    r'''DateTimeUtils.firstDayNextMonth(month: d.month, year: d.year)''',
    r'''DateTime(d.year, d.month + 2, 1)''',
  ),
  (
    r'''datetime.monthDayCount''',
    r'''DateTime($1.year, $1.month + 1, 0).day''',
    r'''DateTime(d.year, d.month + 1, 0).day''',
    r'''DateTimeUtils.monthDayCount(year: d.year, month: d.month)''',
    r'''DateTime(d.year, d.month + 2, 0).day''',
  ),
  (
    r'''datetime.monthDayCount''',
    r'''DateTime($1, $2 + 1, 0).day''',
    r'''DateTime(y, m + 1, 0).day''',
    r'''DateTimeUtils.monthDayCount(year: y, month: m)''',
    r'''DateTime(y, m + 1, 1).day''',
  ),
  (
    r'''datetime.monthDayCount''',
    r'''DateTime($1.year, $1.month + 1, 1).subtract(const Duration(days: 1)).day''',
    r'''DateTime(d.year, d.month + 1, 1).subtract(const Duration(days: 1)).day''',
    r'''DateTimeUtils.monthDayCount(year: d.year, month: d.month)''',
    r'''DateTime(d.year, d.month + 1, 1).subtract(const Duration(days: 2)).day''',
  ),
  (
    r'''datetime.isLeapYear''',
    r'''$1.year % 4 == 0 && ($1.year % 100 != 0 || $1.year % 400 == 0)''',
    r'''d.year % 4 == 0 && (d.year % 100 != 0 || d.year % 400 == 0)''',
    r'''d.isLeapYear()''',
    r'''d.year % 4 == 0 && (d.year % 100 != 0 || d.year % 300 == 0)''',
  ),
  (
    r'''datetime.isLeapYear''',
    r'''$1 % 4 == 0 && ($1 % 100 != 0 || $1 % 400 == 0)''',
    r'''y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)''',
    r'''DateTimeUtils.isLeapYear(year: y)''',
    r'''y % 4 == 0 && (y % 100 != 0 || z % 400 == 0)''',
  ),
  (
    r'''datetime.isLeapYear''',
    r'''($1 % 4 == 0 && $1 % 100 != 0) || $1 % 400 == 0''',
    r'''(y % 4 == 0 && y % 100 != 0) || y % 400 == 0''',
    r'''DateTimeUtils.isLeapYear(year: y)''',
    r'''(y % 4 == 0 && y % 100 != 0) || y % 200 == 0''',
  ),
  (
    r'''datetime.isLeapYear''',
    r'''$1 % 400 == 0 || ($1 % 4 == 0 && $1 % 100 != 0)''',
    r'''y % 400 == 0 || (y % 4 == 0 && y % 100 != 0)''',
    r'''DateTimeUtils.isLeapYear(year: y)''',
    r'''y % 400 == 0 || (y % 4 == 0 && y % 101 != 0)''',
  ),
  (
    r'''datetime.isLeapYear''',
    r'''DateTime($1, 3, 0).day == 29''',
    r'''DateTime(y, 3, 0).day == 29''',
    r'''DateTimeUtils.isLeapYear(year: y)''',
    r'''DateTime(y, 3, 0).day == 28''',
  ),
  (
    r'''datetime.isLeapYear''',
    r'''DateTime($1, 2, 29).month == 2''',
    r'''DateTime(y, 2, 29).month == 2''',
    r'''DateTimeUtils.isLeapYear(year: y)''',
    r'''DateTime(y, 2, 29).month == 3''',
  ),
  (
    r'''datetime.calculateAgeFromDate''',
    r'''$2.year - $1.year - ($2.month < $1.month || ($2.month == $1.month && $2.day < $1.day) ? 1 : 0)''',
    r'''now.year - birth.year - (now.month < birth.month || (now.month == birth.month && now.day < birth.day) ? 1 : 0)''',
    r'''birth.calculateAgeFromDate(now)''',
    r'''now.year - birth.year - (now.month < birth.month || (now.month == birth.month && now.day < other.day) ? 1 : 0)''',
  ),
  (
    r'''datetime.calculateAgeFromNow''',
    r'''DateTime.now().year - $1.year - (DateTime.now().month < $1.month || (DateTime.now().month == $1.month && DateTime.now().day < $1.day) ? 1 : 0)''',
    r'''DateTime.now().year - b.year - (DateTime.now().month < b.month || (DateTime.now().month == b.month && DateTime.now().day < b.day) ? 1 : 0)''',
    r'''b.calculateAgeFromNow()''',
    r'''DateTime.now().year - b.year - (DateTime.now().month < b.month || (DateTime.now().month == b.month && DateTime.now().day < c.day) ? 1 : 0)''',
  ),
  (
    r'''datetime.calculateAgeFromNow''',
    r'''DateTime.now().difference($1).inDays ~/ 365''',
    r'''DateTime.now().difference(b).inDays ~/ 365''',
    r'''b.calculateAgeFromNow()''',
    r'''DateTime.now().difference(b).inDays ~/ 30''',
  ),
  (
    r'''datetime.calculateAgeFromNow''',
    r'''(DateTime.now().difference($1).inDays / 365).floor()''',
    r'''(DateTime.now().difference(b).inDays / 365).floor()''',
    r'''b.calculateAgeFromNow()''',
    r'''(DateTime.now().difference(b).inDays / 30).floor()''',
  ),
  (
    r'''datetime.calculateAgeFromDate''',
    r'''$2.difference($1).inDays ~/ 365''',
    r'''now.difference(b).inDays ~/ 365''',
    r'''b.calculateAgeFromDate(now)''',
    r'''now.difference(b).inDays ~/ 7''',
  ),
  (
    r'''datetime.dayOfYear''',
    r'''$1.difference(DateTime($1.year, 1, 1)).inDays + 1''',
    r'''d.difference(DateTime(d.year, 1, 1)).inDays + 1''',
    r'''d.dayOfYear''',
    r'''d.difference(DateTime(d.year, 1, 1)).inDays + 2''',
  ),
  (
    r'''datetime.dayOfYear''',
    r'''$1.difference(DateTime($1.year)).inDays + 1''',
    r'''d.difference(DateTime(d.year)).inDays + 1''',
    r'''d.dayOfYear''',
    r'''d.difference(DateTime(e.year)).inDays + 1''',
  ),
  (
    r'''datetime.durationBetween''',
    r'''$1.difference($2).abs()''',
    r'''a.difference(b).abs()''',
    r'''durationBetween(b, a)''',
    r'''a.difference(b).inDays''',
  ),
  (
    r'''datetime.getTimeDifferenceMs''',
    r'''$1.difference($2).inMilliseconds.abs()''',
    r'''a.difference(b).inMilliseconds.abs()''',
    r'''a.getTimeDifferenceMs(b)!''',
    r'''a.difference(b).inSeconds.abs()''',
  ),
  (
    r'''datetime.getTimeDifferenceMs''',
    r'''$1.difference($2).inMilliseconds''',
    r'''a.difference(b).inMilliseconds''',
    r'''a.getTimeDifferenceMs(b, isAlwaysPositive: false)!''',
    r'''a.difference(b).inMicroseconds''',
  ),
  (
    r'''datetime.minDate''',
    r'''$1.isAfter($2) ? $2 : $1''',
    r'''a.isAfter(b) ? b : a''',
    r'''DateTimeUtils.minDate(a, b)''',
    r'''a.isAfter(b) ? c : a''',
  ),
  (
    r'''datetime.minDate''',
    r'''$1.isBefore($2) ? $1 : $2''',
    r'''a.isBefore(b) ? a : b''',
    r'''DateTimeUtils.minDate(a, b)''',
    r'''a.isBefore(b) ? b : c''',
  ),
  (
    r'''datetime.maxDate''',
    r'''$1.isBefore($2) ? $2 : $1''',
    r'''a.isBefore(b) ? b : a''',
    r'''DateTimeUtils.maxDate(a, b)''',
    r'''a.isBefore(b) ? c : a''',
  ),
  (
    r'''datetime.maxDate''',
    r'''$1.isAfter($2) ? $1 : $2''',
    r'''a.isAfter(b) ? a : b''',
    r'''DateTimeUtils.maxDate(a, b)''',
    r'''a.isAfter(b) ? b : c''',
  ),
  (
    r'''datetime.clampTo''',
    r'''$1.isBefore($2) ? $2 : $1.isAfter($3) ? $3 : $1''',
    r'''d.isBefore(lo) ? lo : d.isAfter(hi) ? hi : d''',
    r'''d.clampTo(lo, hi)''',
    r'''d.isBefore(lo) ? lo : d.isAfter(hi) ? lo : d''',
  ),
  (
    r'''datetime.clampTo''',
    r'''$1.isBefore($2) ? $2 : ($1.isAfter($3) ? $3 : $1)''',
    r'''d.isBefore(lo) ? lo : (d.isAfter(hi) ? hi : d)''',
    r'''d.clampTo(lo, hi)''',
    r'''d.isBefore(lo) ? lo : (d.isAfter(hi) ? lo : d)''',
  ),
  (
    r'''datetime.clampTo''',
    r'''$1.isAfter($3) ? $3 : $1.isBefore($2) ? $2 : $1''',
    r'''d.isAfter(hi) ? hi : d.isBefore(lo) ? lo : d''',
    r'''d.clampTo(lo, hi)''',
    r'''d.isAfter(hi) ? hi : d.isBefore(lo) ? hi : d''',
  ),
  (
    r'''datetime.minOrNull''',
    r'''$1.reduce((a, b) => a.isBefore(b) ? a : b)''',
    r'''dates.reduce((a, b) => a.isBefore(b) ? a : b)''',
    r'''dates.minOrNull''',
    r'''dates.reduce((a, b) => a.isBefore(b) ? b : a)''',
  ),
  (
    r'''datetime.maxOrNull''',
    r'''$1.reduce((a, b) => a.isAfter(b) ? a : b)''',
    r'''dates.reduce((a, b) => a.isAfter(b) ? a : b)''',
    r'''dates.maxOrNull''',
    r'''dates.reduce((a, b) => a.isAfter(b) ? b : a)''',
  ),
  (
    r'''datetime.isUnixEpochDateTime''',
    r'''$1 == DateTime.utc(1970)''',
    r'''d == DateTime.utc(1970)''',
    r'''d.isUnixEpochDateTime''',
    r'''d == DateTime.utc(1971)''',
  ),
  (
    r'''datetime.isUnixEpochDateTime''',
    r'''$1 == DateTime.utc(1970, 1, 1)''',
    r'''d == DateTime.utc(1970, 1, 1)''',
    r'''d.isUnixEpochDateTime''',
    r'''d == DateTime.utc(1970, 1, 2)''',
  ),
  (
    r'''datetime.isUnixEpochDate''',
    r'''$1.year == 1970 && $1.month == 1 && $1.day == 1''',
    r'''d.year == 1970 && d.month == 1 && d.day == 1''',
    r'''d.isUnixEpochDate''',
    r'''d.year == 1970 && d.month == 1 && d.day == 2''',
  ),
  (
    r'''datetime.fiscalYear''',
    r'''$1.month >= $2 ? $1.year : $1.year - 1''',
    r'''d.month >= sm ? d.year : d.year - 1''',
    r'''d.fiscalYear(startMonth: sm)''',
    r'''d.month >= sm ? d.year : d.year - 2''',
  ),
  (
    r'''datetime.fiscalYear''',
    r'''$1.month < $2 ? $1.year - 1 : $1.year''',
    r'''d.month < sm ? d.year - 1 : d.year''',
    r'''d.fiscalYear(startMonth: sm)''',
    r'''d.month < sm ? d.year - 2 : d.year''',
  ),
  (
    r'''datetime.dayOfMonthOrdinal''',
    r'''$1.day.ordinal()''',
    r'''d.day.ordinal()''',
    r'''d.dayOfMonthOrdinal()''',
    r'''d.month.ordinal()''',
  ),
  (
    r'''duration.reverse''',
    r'''Duration.zero - $1''',
    r'''Duration.zero - elapsed''',
    r'''elapsed.reverse()''',
    r'''Duration.zero - elapsed - other''',
  ),
  (
    r'''duration.reverse''',
    r'''Duration(microseconds: -$1.inMicroseconds)''',
    r'''Duration(microseconds: -elapsed.inMicroseconds)''',
    r'''elapsed.reverse()''',
    r'''Duration(microseconds: -elapsed.inMilliseconds)''',
  ),
];

String _wrap(String expr) => 'void t() { final x = $expr; }';

String _libText(String import) {
  final rel = import.replaceFirst('package:saropa_dart_utils/', '');
  final libDir =
      Platform.environment['SAROPA_UTILS_LIB'] ?? p.join('..', '..', 'lib');
  final f = File(p.join(libDir, rel));
  if (!f.existsSync()) return '';
  final text = f.readAsStringSync();
  final buf = StringBuffer(text);
  for (final m in RegExp(r"part '([^']+)';").allMatches(text)) {
    final part = File(p.join(f.parent.path, m.group(1)!));
    if (part.existsSync()) buf.write(part.readAsStringSync());
  }
  return buf.toString();
}

void main() {
  final dir =
      Platform.environment['SAROPA_SCAN_CATALOG'] ??
      p.join('assets', 'catalog');
  final file = File(p.join(dir, 'seeds_datetime.json'));
  final raw = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final entries = [
    for (final e in raw['entries'] as List<dynamic>)
      CatalogEntry.fromJson(e as Map<String, dynamic>),
  ];
  final byKey = {for (final c in _cases) '${c.$1}|${c.$2}': c};

  test('at least 50 rules, every rule has exactly one fixture', () {
    expect(entries.length, greaterThanOrEqualTo(50));
    expect(
      byKey.length,
      _cases.length,
      reason: 'duplicate id+pattern in fixtures',
    );
    expect(
      entries.map((e) => '${e.id}|${e.pattern}').toSet(),
      byKey.keys.toSet(),
    );
  });

  for (final e in entries) {
    final c = byKey['${e.id}|${e.pattern}'];
    if (c == null) continue;
    group('${e.id}  ${e.pattern}', () {
      final m = CatalogMatcher([e]);
      List<Finding> scan(String expr) =>
          m.scanSource(_wrap(expr), 'lib/t.dart');

      test('metadata is sane', () {
        expect(e.matcher, 'tokens');
        expect(const ['safe', 'review'], contains(e.safety));
        expect(e.confidence, inInclusiveRange(0.3, 0.99));
        expect(e.message, isNotEmpty);
        expect(e.replacement, isNotEmpty);
        expect(e.import, startsWith('package:saropa_dart_utils/datetime/'));
        if (e.safety == 'safe')
          expect(e.confidence, greaterThanOrEqualTo(0.55));
      });

      test('util exists in the import file', () {
        final text = _libText(e.import);
        expect(text, isNotEmpty, reason: 'missing ${e.import}');
        for (final part in e.util.split('.')) {
          expect(
            text,
            contains(part),
            reason: '${e.util} not found in ${e.import}',
          );
        }
      });

      test('positive fixture is found with the expected fix', () {
        final fs = scan(c.$3);
        expect(fs, hasLength(1), reason: c.$3);
        final f = fs.single;
        expect(f.ruleId, e.id);
        expect(f.fix, isNotNull);
        expect(f.fix!.safety, e.safety);
        expect(f.fix!.edits.single.newText, c.$4);
        expect(f.fix!.addImports, [e.import]);
        expect(f.confidence, e.confidence);
      });

      test('fixed code parses', () {
        final r = parseString(content: _wrap(c.$4), throwIfDiagnostics: false);
        expect(r.errors, isEmpty, reason: c.$4);
      });

      test('near-miss negative fixture is not found', () {
        expect(scan(c.$5), isEmpty, reason: c.$5);
      });
    });
  }

  test('whole catalog still loads and compiles with these rules', () async {
    final all = loadCatalog(Directory(dir));
    final matcher = CatalogMatcher(all);
    expect(matcher.ruleCount, greaterThanOrEqualTo(entries.length));
  });
}
