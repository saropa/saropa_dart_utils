const String _kDay = 'day';
const String _kDays = 'days';
const String _kHour = 'hour';
const String _kHours = 'hours';
const String _kMinute = 'minute';
const String _kMinutes = 'minutes';
const String _kSecond = 'second';
const String _kSeconds = 'seconds';
const String _kMs = 'ms';
const String _kZeroS = '0s';
const String _kZeroSeconds = '0 seconds';

/// formatDuration's display options, bundled so the private formatter stays
/// within the three-parameter limit.
typedef _FormatOptions = ({bool isShort, bool isIncludeSeconds, bool isIncludeMilliseconds});

String? _formatUnit(
  int value,
  bool isShort,
  String shortSuffix,
  String singular,
  String plural,
) {
  if (value == 0) return null;
  return isShort ? '${value}$shortSuffix' : '$value ${value == 1 ? singular : plural}';
}

String? _secondsPart(int seconds, bool isIncludeSeconds, bool isShort) {
  // Caller opted out of seconds entirely.
  if (!isIncludeSeconds) return null;
  // Bug fix: this also emitted the "0s" label for any sub-second duration, so
  // 500 ms with milliseconds on printed '0s 500ms' (and '-0s 500ms' when
  // negative). The zero label now comes only from _formatMagnitude's fallback,
  // i.e. when no unit at all is shown. _formatUnit returns null for 0 and
  // gives the same short/long text the other units use.
  return _formatUnit(seconds, isShort, 's', _kSecond, _kSeconds);
}

String? _millisPart(int millis, bool isIncludeMilliseconds, bool isShort) {
  if (!isIncludeMilliseconds || millis == 0) return null;
  return isShort ? '${millis}$_kMs' : '$millis $_kMs';
}

/// Formats [Duration] as a short string (e.g. "2h 30m" or "1d 2h").
///
/// [isIncludeSeconds] and [isIncludeMilliseconds] add smaller units when non-zero.
///
/// A negative duration formats its magnitude with a leading minus
/// (`-90 min` -> `-1h 30m`). When nothing non-zero is shown (e.g. -500 ms
/// without milliseconds) the zero label is returned unsigned. The one
/// unsupported input is the most negative Duration, whose magnitude overflows.
///
/// Sub-second durations: the zero label (`0s` / `0 seconds`) appears only when
/// no unit is shown, so `500 ms` with [isIncludeMilliseconds] is `500ms`
/// (`-500ms` when negative), never `0s 500ms`. Sub-millisecond remainders are
/// dropped, so -500 µs formats as the unsigned `0s`.
/// Audited: 2026-06-12 11:26 EDT
String formatDuration(
  Duration d, {
  bool isShort = true,
  bool isIncludeSeconds = true,
  bool isIncludeMilliseconds = false,
}) {
  // Bug fix: Dart's % is always non-negative, so a negative duration wrapped
  // (-90 min printed as '23h 30m'). Format the magnitude, then add the sign.
  final _FormatOptions options = (
    isShort: isShort,
    isIncludeSeconds: isIncludeSeconds,
    isIncludeMilliseconds: isIncludeMilliseconds,
  );
  final String text = _formatMagnitude(d.abs(), options);
  // No sign on the zero labels: "-0s" would claim a negative amount was shown.
  if (!d.isNegative || text == _kZeroS || text == _kZeroSeconds) {
    return text;
  }
  return '-$text';
}

/// Formats a NON-negative [d]; [formatDuration] handles the sign. The options
/// travel as one record to stay within the three-parameter limit.
String _formatMagnitude(Duration d, _FormatOptions options) {
  // Options are read in place (not unpacked into locals) to keep this
  // function within the 20-line limit.
  final bool isShort = options.isShort;
  final List<String> parts = <String>[];
  final String? dPart = _formatUnit(d.inDays, isShort, 'd', _kDay, _kDays);
  if (dPart != null) parts.add(dPart);
  final String? hPart = _formatUnit(d.inHours % 24, isShort, 'h', _kHour, _kHours);
  if (hPart != null) parts.add(hPart);
  final String? mPart = _formatUnit(d.inMinutes % 60, isShort, 'm', _kMinute, _kMinutes);
  if (mPart != null) parts.add(mPart);
  final int seconds = d.inSeconds % 60;
  final String? sPart = _secondsPart(seconds, options.isIncludeSeconds, isShort);
  if (sPart != null) parts.add(sPart);
  final int millis = d.inMilliseconds % 1000;
  final String? msPart = _millisPart(millis, options.isIncludeMilliseconds, isShort);
  if (msPart != null) parts.add(msPart);
  return parts.isEmpty ? (isShort ? _kZeroS : _kZeroSeconds) : parts.join(' ');
}
