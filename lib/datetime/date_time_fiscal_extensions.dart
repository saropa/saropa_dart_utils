import 'package:meta/meta.dart';
import 'package:saropa_dart_utils/datetime/date_constants.dart';
import 'package:saropa_dart_utils/datetime/date_time_utils.dart';

/// Fiscal year start/end (configurable start month).
extension DateTimeFiscalExtensions on DateTime {
  /// Fiscal year when year starts in [startMonth] (1–12). E.g. startMonth 4 → FY runs Apr–Mar.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  int fiscalYear({int startMonth = 1}) {
    if (startMonth < 1 || startMonth > DateConstants.maxMonth) return year;
    if (month >= startMonth) return year;
    return year - 1;
  }

  /// Start of fiscal year (first day of [startMonth] at 00:00:00).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  DateTime startOfFiscalYear({int startMonth = 1}) {
    // ignore: saropa_lints/avoid_datetime_constructor, saropa_lints/avoid_datetime_constructor_unvalidated -- year from this valid DateTime; month and day default to 1
    if (startMonth < 1 || startMonth > DateConstants.maxMonth) return DateTime(year);
    final int fy = fiscalYear(startMonth: startMonth);
    // ignore: saropa_lints/avoid_datetime_constructor, saropa_lints/avoid_datetime_constructor_unvalidated -- startMonth is range-checked 1..12 by the guard above; the omitted day defaults to 1
    return DateTime(fy, startMonth);
  }

  /// End of fiscal year (last day of (startMonth-1) at 23:59:59.999999).
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  DateTime endOfFiscalYear({int startMonth = 1}) {
    if (startMonth < 1 || startMonth > DateConstants.maxMonth) {
      // ignore: saropa_lints/avoid_datetime_constructor, saropa_lints/avoid_datetime_constructor_unvalidated -- year from this valid DateTime; December, decemberLastDay and the time literals are all in range
      return DateTime(year, DateTime.december, DateConstants.decemberLastDay, 23, 59, 59, 999, 999);
    }
    final int fy = fiscalYear(startMonth: startMonth);
    final int endMonth = startMonth == 1 ? DateTime.december : startMonth - 1;
    final int endYear = startMonth == 1 ? fy : fy + 1;
    final int lastDay = DateTimeUtils.monthDayCount(year: endYear, month: endMonth);
    // ignore: saropa_lints/avoid_datetime_constructor, saropa_lints/avoid_datetime_constructor_unvalidated -- endMonth is 1..12 (startMonth validated above) and lastDay is monthDayCount for it; time literals are in range
    return DateTime(endYear, endMonth, lastDay, 23, 59, 59, 999, 999);
  }
}
