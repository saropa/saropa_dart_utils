/// Rounds [value] to [digits] decimal places via the toStringAsFixed idiom.
///
/// Single source of truth for report/JSON rounding. The old inline
/// `double.parse(v.toStringAsFixed(n))` threw FormatException if the
/// rendered string was ever unparseable; tryParse with the original value as
/// fallback means a report can never crash on a degenerate number, and valid
/// input yields the identical rounded value.
double roundTo(double value, int digits) =>
    double.tryParse(value.toStringAsFixed(digits)) ?? value;
