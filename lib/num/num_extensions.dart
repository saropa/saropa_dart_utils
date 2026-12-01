import 'package:meta/meta.dart';

/// Extension methods for `num` covering sign checks and string length.
extension NumberExtensions on num {
  /// Returns `true` if the number is not zero and not negative.
  ///
  /// This is a convenient way to check if a number is strictly positive.
  ///
  /// Example:
  /// ```dart
  /// 5.isNotZeroOrNegative; // Returns true
  /// 0.isNotZeroOrNegative; // Returns false
  /// (-3).isNotZeroOrNegative; // Returns false
  /// ```
  ///
  /// `NaN` is neither positive nor zero-or-negative, so both this and
  /// [isZeroOrNegative] return `false` for it (they are strict complements only
  /// for non-NaN values). The old `this != 0 && !isNegative` form wrongly
  /// classified `NaN` as positive.
  /// Audited: 2026-06-13
  @useResult
  bool get isNotZeroOrNegative => this > 0;

  /// Returns `true` if the number is zero or negative.
  ///
  /// This is a convenient way to check if a number is not strictly positive.
  ///
  /// Example:
  /// ```dart
  /// 5.isZeroOrNegative; // Returns false
  /// 0.isZeroOrNegative; // Returns true
  /// (-3).isZeroOrNegative; // Returns true
  /// ```
  ///
  /// Returns `false` for `NaN` (see [isNotZeroOrNegative]).
  /// Audited: 2026-06-13
  @useResult
  bool get isZeroOrNegative => this <= 0;

  /// Returns the number of characters in the string representation of this number.
  ///
  /// For negative numbers, the leading `'-'` is included. For decimal numbers,
  /// the `'.'` is included.
  ///
  /// **Note:** numbers whose absolute value is ≥ 1e21 are represented in
  /// scientific notation by Dart's `toString()` (e.g. `1000000000000000000000`
  /// becomes `"1e+21"`). For such values this method counts the characters of
  /// the scientific notation string, not the full decimal digit count. Use
  /// `BigInt.from(n).toString().length` if you need the true digit count for
  /// large integers.
  ///
  /// Example:
  /// ```dart
  /// 123.length(); // Returns 3
  /// (-123).length(); // Returns 4 (includes '-')
  /// 123.45.length(); // Returns 6 (includes '.')
  /// ```
  ///
  /// NOTE: negative zero is removed when formatting. I.e. -0 becomes 0
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  int length() => toString().length;
}

/// Extension methods for nullable `num?`.
extension NumberNullableExtensions on num? {
  /// Returns `true` if the nullable number is not null, not zero, and not negative.
  ///
  /// This is a null-safe version of `isNotZeroOrNegative` for nullable numbers.
  ///
  /// Example:
  /// ```dart
  /// num? n1 = 5; n1.isNotNullZeroOrNegative; // Returns true
  /// num? n2 = null; n2.isNotNullZeroOrNegative; // Returns false
  /// num? n3 = 0; n3.isNotNullZeroOrNegative; // Returns false
  /// num? n4 = -3; n4.isNotNullZeroOrNegative; // Returns false
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isNotNullZeroOrNegative {
    // A local copy of `this` lets the null check promote it to a non-null num.
    final value = this;

    // ignore: unused_result -- false positive: result is consumed by the && expression
    return value != null && value.isNotZeroOrNegative;
  }

  /// Returns `true` if the nullable number is null, zero, or negative.
  ///
  /// This is a null-safe version of `isZeroOrNegative` for nullable numbers.
  ///
  /// Example:
  /// ```dart
  /// num? n1 = 5; n1.isNullZeroOrNegative; // Returns false
  /// num? n2 = null; n2.isNullZeroOrNegative; // Returns true
  /// num? n3 = 0; n3.isNullZeroOrNegative; // Returns true
  /// num? n4 = -3; n4.isNullZeroOrNegative; // Returns true
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isNullZeroOrNegative {
    // A local copy of `this` lets the null check promote it to a non-null num.
    final value = this;

    // ignore: unused_result -- false positive: result is consumed by the || expression
    return value == null || value.isZeroOrNegative;
  }

  /// Returns `true` if the nullable number is null or zero.
  ///
  /// Example:
  /// ```dart
  /// num? n1 = 5; n1.isNullOrZero; // Returns false
  /// num? n2 = null; n2.isNullOrZero; // Returns true
  /// num? n3 = 0; n3.isNullOrZero; // Returns true
  /// num? n4 = -3; n4.isNullOrZero; // Returns false
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isNullOrZero => this == null || this == 0;

  /// Returns `true` if the nullable number is not null and not zero.
  ///
  /// Example:
  /// ```dart
  /// num? n1 = 5; n1.isNotNullOrZero; // Returns true
  /// num? n2 = null; n2.isNotNullOrZero; // Returns false
  /// num? n3 = 0; n3.isNotNullOrZero; // Returns false
  /// num? n4 = -3; n4.isNotNullOrZero; // Returns true
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isNotNullOrZero => this != null && this != 0;

  /// Returns `true` if the nullable number is not null and greater than zero.
  ///
  /// Example:
  /// ```dart
  /// num? n1 = 5; n1.isGreaterThanZero; // Returns true
  /// num? n2 = null; n2.isGreaterThanZero; // Returns false
  /// num? n3 = 0; n3.isGreaterThanZero; // Returns false
  /// num? n4 = -3; n4.isGreaterThanZero; // Returns false
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isGreaterThanZero {
    final num? self = this;

    return self != null && self > 0;
  }

  /// Returns `true` if the nullable number is not null and greater than one.
  ///
  /// Example:
  /// ```dart
  /// num? n1 = 5; n1.isGreaterThanOne; // Returns true
  /// num? n2 = null; n2.isGreaterThanOne; // Returns false
  /// num? n3 = 1; n3.isGreaterThanOne; // Returns false
  /// num? n4 = 0; n4.isGreaterThanOne; // Returns false
  /// num? n5 = -3; n5.isGreaterThanOne; // Returns false
  /// ```
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  bool get isGreaterThanOne {
    final num? self = this;

    return self != null && self > 1;
  }

  /// Converts this nullable num to a double, or returns null if null.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  double? toDoubleOrNull() => this?.toDouble();

  /// Converts this nullable num to an int, or returns null if null.
  /// Audited: 2026-06-12 11:26 EDT
  @useResult
  int? toIntOrNull() => this?.toInt();
}
