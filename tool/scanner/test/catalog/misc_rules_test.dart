import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

/// One fixture per catalog entry in `assets/catalog/seeds_misc.json`:
/// [pos] must produce a finding for [id] (and, when the rule has a
/// replacement, applying its edit must give exactly [fixed], which must parse);
/// [neg] is a near miss that must not produce a finding for [id].
class _Case {
  const _Case(this.id, this.pattern, this.pos, this.fixed, this.neg);
  final String id;
  final String pattern;
  final String pos;
  final String? fixed;
  final String neg;
}

const List<_Case> _cases = <_Case>[
  _Case(
    r'''num.isBetween''',
    r'''$1 >= $2 && $1 <= $3''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x >= a && x <= b;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isBetween(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x >= a && y <= b;''',
  ),
  _Case(
    r'''num.isBetween''',
    r'''$2 <= $1 && $1 <= $3''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a <= x && x <= b;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isBetween(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a <= x && y <= b;''',
  ),
  _Case(
    r'''num.isBetween''',
    r'''$1 <= $3 && $1 >= $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x <= b && x >= a;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isBetween(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x <= b && y >= a;''',
  ),
  _Case(
    r'''num.isInRangeExclusive''',
    r'''$1 > $2 && $1 < $3''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x > a && x < b;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isInRangeExclusive(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x > a && y < b;''',
  ),
  _Case(
    r'''num.isInRangeExclusive''',
    r'''$2 < $1 && $1 < $3''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a < x && x < b;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isInRangeExclusive(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a < x && y < b;''',
  ),
  _Case(
    r'''num.isNotBetween''',
    r'''$1 < $2 || $1 > $3''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x < a || x > b;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isNotBetween(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x < a || y > b;''',
  ),
  _Case(
    r'''num.forceInRange''',
    r'''$1 < $2 ? $2 : ($1 > $3 ? $3 : $1)''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x < a ? a : (x > b ? b : x);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.forceInRange(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x < a ? a : (x > b ? c : x);''',
  ),
  _Case(
    r'''num.clampToInt''',
    r'''$1.round().clamp($A, $B).toInt()''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.round().clamp(0, 10).toInt();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.clampToInt(0, 10);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.round().clamp(0, 10);''',
  ),
  _Case(
    r'''int.forceBetween''',
    r'''$1.clamp($A, $B).toInt()''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.clamp(0, 10).toInt();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.forceBetween(0, 10);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.clamp(0, 10);''',
  ),
  _Case(
    r'''double.forceBetween''',
    r'''$1.clamp($A, $B).toDouble()''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.clamp(0.0, 1.0).toDouble();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.forceBetween(0.0, 1.0);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.clamp(0.0, 1.0);''',
  ),
  _Case(
    r'''num.clampNonNegative''',
    r'''max(0, $1)''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => max(0, x);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.clampNonNegative();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => max(2, x);''',
  ),
  _Case(
    r'''num.clampNonNegative''',
    r'''math.max(0, $1)''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => math.max(0, x);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.clampNonNegative();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => math.max(2, x);''',
  ),
  _Case(
    r'''num.lerp''',
    r'''$1 * (1 - $3) + $2 * $3''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x * (1 - t) + y * t;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => lerp(x, y, t);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x * (1 - t) + y * u;''',
  ),
  _Case(
    r'''num.roundToMultiple''',
    r'''($1 / $2).round() * $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x / m).round() * m;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.roundToMultiple(m);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x / m).round() * n;''',
  ),
  _Case(
    r'''num.floorToMultiple''',
    r'''($1 / $2).floor() * $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x / m).floor() * m;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.floorToMultiple(m);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x / m).floor() * n;''',
  ),
  _Case(
    r'''num.ceilToMultiple''',
    r'''($1 / $2).ceil() * $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x / m).ceil() * m;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.ceilToMultiple(m);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x / m).ceil() * n;''',
  ),
  _Case(
    r'''num.divideSafe''',
    r'''$2 == 0 ? 0.0 : $1 / $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d == 0 ? 0.0 : n / d;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.divideSafe(d);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d == 0 ? 0.0 : n / e;''',
  ),
  _Case(
    r'''num.divideSafe''',
    r'''$2 != 0 ? $1 / $2 : 0.0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d != 0 ? n / d : 0.0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.divideSafe(d);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d != 0 ? n / e : 0.0;''',
  ),
  _Case(
    r'''num.divideSafe''',
    r'''$2 != 0 ? $1 / $2 : 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d != 0 ? n / d : 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.divideSafe(d);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d != 0 ? n / e : 0;''',
  ),
  _Case(
    r'''num.safeDivide''',
    r'''$2 == 0 ? null : $1 / $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d == 0 ? null : n / d;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => safeDivide(n, d);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d == 0 ? null : n / e;''',
  ),
  _Case(
    r'''num.safeDivide''',
    r'''$2 != 0 ? $1 / $2 : null''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d != 0 ? n / d : null;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => safeDivide(n, d);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d != 0 ? n / e : null;''',
  ),
  _Case(
    r'''num.percentageChangeFrom''',
    r'''$2 == 0 ? 0.0 : ($1 - $2) / $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => o == 0 ? 0.0 : (t - o) / o;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => t.percentageChangeFrom(o);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => o == 0 ? 0.0 : (t - g) / o;''',
  ),
  _Case(
    r'''num.percentageChangeFrom''',
    r'''$2 == 0 ? 0 : ($1 - $2) / $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => o == 0 ? 0 : (t - o) / o;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => t.percentageChangeFrom(o);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => o == 0 ? 0 : (t - g) / o;''',
  ),
  _Case(
    r'''num.percentageOf''',
    r'''$1 / $2 * 100''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n / t * 100;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.percentageOf(t) * 100;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n / t * 10;''',
  ),
  _Case(
    r'''num.percentageOf''',
    r'''$1 * 100 / $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n * 100 / t;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.percentageOf(t) * 100;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n * 10 / t;''',
  ),
  _Case(
    r'''num.isInteger''',
    r'''$1.truncateToDouble() == $1''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.truncateToDouble() == x;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isInteger;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.truncateToDouble() == y;''',
  ),
  _Case(
    r'''num.isInteger''',
    r'''$1.floorToDouble() == $1''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.floorToDouble() == x;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isInteger;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.floorToDouble() == y;''',
  ),
  _Case(
    r'''num.isInteger''',
    r'''$1.roundToDouble() == $1''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.roundToDouble() == x;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isInteger;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.roundToDouble() == y;''',
  ),
  _Case(
    r'''num.isInteger''',
    r'''$1.ceilToDouble() == $1''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.ceilToDouble() == x;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isInteger;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.ceilToDouble() == y;''',
  ),
  _Case(
    r'''num.isInteger''',
    r'''$1 % 1 == 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x % 1 == 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isInteger;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x % 1 == 2;''',
  ),
  _Case(
    r'''double.hasDecimals''',
    r'''$1 % 1 != 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x % 1 != 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.hasDecimals;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x % 2 != 0;''',
  ),
  _Case(
    r'''num.isNullOrZero''',
    r'''$1 == null || $1 == 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x == null || x == 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isNullOrZero;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x == null || y == 0;''',
  ),
  _Case(
    r'''num.isNullOrZero''',
    r'''($1 ?? 0) == 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x ?? 0) == 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isNullOrZero;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x ?? 0) == 1;''',
  ),
  _Case(
    r'''num.isNotNullOrZero''',
    r'''$1 != null && $1 != 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x != null && x != 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isNotNullOrZero;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x != null && y != 0;''',
  ),
  _Case(
    r'''num.isNotNullOrZero''',
    r'''($1 ?? 0) != 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x ?? 0) != 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isNotNullOrZero;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x ?? 0) != 1;''',
  ),
  _Case(
    r'''num.isGreaterThanZero''',
    r'''$1 != null && $1 > 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x != null && x > 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isGreaterThanZero;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x != null && y > 0;''',
  ),
  _Case(
    r'''num.isGreaterThanZero''',
    r'''($1 ?? 0) > 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x ?? 0) > 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isGreaterThanZero;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x ?? 0) > 5;''',
  ),
  _Case(
    r'''num.isGreaterThanOne''',
    r'''$1 != null && $1 > 1''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x != null && x > 1;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isGreaterThanOne;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x != null && y > 1;''',
  ),
  _Case(
    r'''num.isGreaterThanOne''',
    r'''($1 ?? 0) > 1''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x ?? 0) > 1;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isGreaterThanOne;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x ?? 0) > 2;''',
  ),
  _Case(
    r'''num.isNullZeroOrNegative''',
    r'''$1 == null || $1 <= 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x == null || x <= 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isNullZeroOrNegative;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x == null || y <= 0;''',
  ),
  _Case(
    r'''num.isNullZeroOrNegative''',
    r'''($1 ?? 0) <= 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x ?? 0) <= 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x.isNullZeroOrNegative;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x ?? 0) <= 1;''',
  ),
  _Case(
    r'''num.NumUtils.maxOf''',
    r'''$1 == null ? $2 : $2 == null ? $1 : $1 > $2 ? $1 : $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a == null ? b : b == null ? a : a > b ? a : b;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => NumUtils.maxOf(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a == null ? b : b == null ? a : a < b ? a : b;''',
  ),
  _Case(
    r'''num.sum''',
    r'''$1.fold<num>(0, (a, b) => a + b)''',
    r'''Object? f(List<num> xs) => xs.fold<num>(0, (a, b) => a + b);''',
    r'''Object? f(List<num> xs) => xs.sum;''',
    r'''Object? f(List<num> xs) => xs.fold<num>(1, (a, b) => a + b);''',
  ),
  _Case(
    r'''num.sum''',
    r'''$1.fold<num>(0, (sum, e) => sum + e)''',
    r'''Object? f(List<num> xs) => xs.fold<num>(0, (sum, e) => sum + e);''',
    r'''Object? f(List<num> xs) => xs.sum;''',
    r'''Object? f(List<num> xs) => xs.fold<num>(0, (sum, e) => sum * e);''',
  ),
  _Case(
    r'''num.sum''',
    r'''$1.fold(0, (a, b) => a + b)''',
    r'''Object? f(List<num> xs) => xs.fold(0, (a, b) => a + b);''',
    r'''Object? f(List<num> xs) => xs.sum;''',
    r'''Object? f(List<num> xs) => xs.fold(0, (a, b) => a - b);''',
  ),
  _Case(
    r'''num.sum''',
    r'''$1.fold(0.0, (a, b) => a + b)''',
    r'''Object? f(List<num> xs) => xs.fold(0.0, (a, b) => a + b);''',
    r'''Object? f(List<num> xs) => xs.sum;''',
    r'''Object? f(List<num> xs) => xs.fold(0.0, (a, b) => a - b);''',
  ),
  _Case(
    r'''num.average''',
    r'''$1.reduce((a, b) => a + b) / $1.length''',
    r'''Object? f(List<num> xs, List<num> ys) => xs.reduce((a, b) => a + b) / xs.length;''',
    r'''Object? f(List<num> xs, List<num> ys) => xs.average;''',
    r'''Object? f(List<num> xs, List<num> ys) => xs.reduce((a, b) => a + b) / ys.length;''',
  ),
  _Case(
    r'''num.average''',
    r'''$1.sum / $1.length''',
    r'''Object? f(List<num> xs, List<num> ys) => xs.sum / xs.length;''',
    r'''Object? f(List<num> xs, List<num> ys) => xs.average;''',
    r'''Object? f(List<num> xs, List<num> ys) => xs.sum / ys.length;''',
  ),
  _Case(
    r'''num.maxOfMany''',
    r'''$1.reduce(max)''',
    r'''Object? f(List<num> xs) => xs.reduce(max);''',
    r'''Object? f(List<num> xs) => maxOfMany(xs);''',
    r'''Object? f(List<num> xs) => xs.reduce(max2);''',
  ),
  _Case(
    r'''num.maxOfMany''',
    r'''$1.reduce(math.max)''',
    r'''Object? f(List<num> xs) => xs.reduce(math.max);''',
    r'''Object? f(List<num> xs) => maxOfMany(xs);''',
    r'''Object? f(List<num> xs) => xs.reduce(math.max2);''',
  ),
  _Case(
    r'''num.minOfMany''',
    r'''$1.reduce(min)''',
    r'''Object? f(List<num> xs) => xs.reduce(min);''',
    r'''Object? f(List<num> xs) => minOfMany(xs);''',
    r'''Object? f(List<num> xs) => xs.reduce(min2);''',
  ),
  _Case(
    r'''num.minOfMany''',
    r'''$1.reduce(math.min)''',
    r'''Object? f(List<num> xs) => xs.reduce(math.min);''',
    r'''Object? f(List<num> xs) => minOfMany(xs);''',
    r'''Object? f(List<num> xs) => xs.reduce(math.min2);''',
  ),
  _Case(
    r'''int.countDigits''',
    r'''$1.abs().toString().length''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.abs().toString().length;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.countDigits();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.toString().length;''',
  ),
  _Case(
    r'''int.padWithZeros''',
    r'''$1.toString().padLeft($A, '0')''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.toString().padLeft(3, '0');''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => padWithZeros(n, 3);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => n.toString().padLeft(3, ' ');''',
  ),
  _Case(
    r'''int.modulo''',
    r'''($1 % $2 + $2) % $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x % m + m) % m;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => modulo(x, m);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (x % m + n) % m;''',
  ),
  _Case(
    r'''int.isPowerOfTwo''',
    r'''$1 > 0 && ($1 & ($1 - 1)) == 0''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x > 0 && (x & (x - 1)) == 0;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => isPowerOfTwo(x);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => x > 0 && (x & (y - 1)) == 0;''',
  ),
  _Case(
    r'''num.degreesToRadians''',
    r'''$1 * math.pi / 180''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d * math.pi / 180;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => degreesToRadians(d);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d * math.pi / 90;''',
  ),
  _Case(
    r'''num.radiansToDegrees''',
    r'''$1 * 180 / math.pi''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => r * 180 / math.pi;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => radiansToDegrees(r);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => r * 90 / math.pi;''',
  ),
  _Case(
    r'''num.degreesToRadians''',
    r'''$1 * pi / 180''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d * pi / 180;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => degreesToRadians(d);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => d * pi / 90;''',
  ),
  _Case(
    r'''num.radiansToDegrees''',
    r'''$1 * 180 / pi''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => r * 180 / pi;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => radiansToDegrees(r);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => r * 90 / pi;''',
  ),
  _Case(
    r'''double.isCloseTo''',
    r'''($1 - $2).abs() < $3''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (a - b).abs() < t;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a.isCloseTo(b, absoluteTolerance: t);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (a - b).abs() > t;''',
  ),
  _Case(
    r'''double.isCloseTo''',
    r'''($1 - $2).abs() <= $3''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (a - b).abs() <= t;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a.isCloseTo(b, absoluteTolerance: t);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => (a - b).abs() > t;''',
  ),
  _Case(
    r'''int.isqrt''',
    r'''sqrt($1).floor()''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => sqrt(n).floor();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => isqrt(n);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => sqrt(n).ceil();''',
  ),
  _Case(
    r'''int.isqrt''',
    r'''math.sqrt($1).floor()''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => math.sqrt(n).floor();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => isqrt(n);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => math.sqrt(n).ceil();''',
  ),
  _Case(
    r'''int.isqrt''',
    r'''sqrt($1).toInt()''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => sqrt(n).toInt();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => isqrt(n);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => sqrt(n).ceil();''',
  ),
  _Case(
    r'''int.isqrt''',
    r'''math.sqrt($1).toInt()''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => math.sqrt(n).toInt();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => isqrt(n);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => math.sqrt(n).ceil();''',
  ),
  _Case(
    r'''int.lcm''',
    r'''$1 * $2 ~/ gcd($1, $2)''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a * b ~/ gcd(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => lcm(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a * b ~/ gcd(a, c);''',
  ),
  _Case(
    r'''int.lcm''',
    r'''$1 ~/ gcd($1, $2) * $2''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a ~/ gcd(a, b) * b;''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => lcm(a, b);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => a ~/ gcd(a, b) * c;''',
  ),
  _Case(
    r'''bool.toBool''',
    r"""$1.toLowerCase() == 'true'""",
    r'''Object? f(String s) => s.toLowerCase() == 'true';''',
    r'''Object? f(String s) => s.toBool();''',
    r'''Object? f(String s) => s.toLowerCase() == 'false';''',
  ),
  _Case(
    r'''bool.toBool''',
    r"""$1?.toLowerCase() == 'true'""",
    r'''Object? f(String? s) => s?.toLowerCase() == 'true';''',
    r'''Object? f(String? s) => s.toBool();''',
    r'''Object? f(String? s) => s?.toLowerCase() == 'yes';''',
  ),
  _Case(
    r'''bool.toBoolNullable''',
    r'''$1.toLowerCase() == 'true' ? true : $1.toLowerCase() == 'false' ? false : null''',
    r'''Object? f(String s) => s.toLowerCase() == 'true' ? true : s.toLowerCase() == 'false' ? false : null;''',
    r'''Object? f(String s) => s.toBoolNullable();''',
    r'''Object? f(String s) => s.toLowerCase() == 'true' ? true : s.toLowerCase() == 'no' ? false : null;''',
  ),
  _Case(
    r'''bool.toBoolNullable''',
    r'''bool.tryParse($1, caseSensitive: false)''',
    r'''Object? f(String s) => bool.tryParse(s, caseSensitive: false);''',
    r'''Object? f(String s) => s.toBoolNullable();''',
    r'''Object? f(String s) => bool.tryParse(s);''',
  ),
  _Case(
    r'''bool.countTrue''',
    r'''\.where\(\((\w+)\)\s*=>\s*\1\)\.length''',
    r'''Object? f(List<bool> bs) => bs.where((b) => b).length;''',
    null,
    r'''Object? f(List<bool> bs) => bs.where((b) => !b).length;''',
  ),
  _Case(
    r'''bool.countFalse''',
    r'''\.where\(\((\w+)\)\s*=>\s*!\1\)\.length''',
    r'''Object? f(List<bool> bs) => bs.where((b) => !b).length;''',
    null,
    r'''Object? f(List<bool> bs) => bs.where((b) => b).length;''',
  ),
  _Case(
    r'''bool.anyTrue''',
    r'''\.any\(\((\w+)\)\s*=>\s*\1\)''',
    r'''Object? f(List<bool> bs) => bs.any((b) => b);''',
    null,
    r'''Object? f(List<bool> bs) => bs.any((b) => b > 1);''',
  ),
  _Case(
    r'''bool.anyFalse''',
    r'''\.any\(\((\w+)\)\s*=>\s*!\1\)''',
    r'''Object? f(List<bool> bs) => bs.any((b) => !b);''',
    null,
    r'''Object? f(List<bool> bs) => bs.any((b) => b);''',
  ),
  _Case(
    r'''enum.byNameTry''',
    r'''$1.values.firstWhereOrNull((e) => e.name == $2)''',
    r'''Object? f(String? s) => Color.values.firstWhereOrNull((e) => e.name == s);''',
    r'''Object? f(String? s) => Color.values.byNameTry(s);''',
    r'''Object? f(String? s) => Color.values.firstWhereOrNull((e) => e.index == s);''',
  ),
  _Case(
    r'''enum.byNameTry''',
    r'''$1.values.firstWhereOrNull((v) => v.name == $2)''',
    r'''Object? f(String? s) => Color.values.firstWhereOrNull((v) => v.name == s);''',
    r'''Object? f(String? s) => Color.values.byNameTry(s);''',
    r'''Object? f(String? s) => Color.values.firstWhereOrNull((v) => v.index == s);''',
  ),
  _Case(
    r'''enum.byNameTry''',
    r'''$1.values.firstWhereOrNull((x) => x.name == $2)''',
    r'''Object? f(String? s) => Color.values.firstWhereOrNull((x) => x.name == s);''',
    r'''Object? f(String? s) => Color.values.byNameTry(s);''',
    r'''Object? f(String? s) => Color.values.firstWhereOrNull((x) => x.index == s);''',
  ),
  _Case(
    r'''enum.byNameTry''',
    r'''$1.values.firstWhereOrNull((value) => value.name == $2)''',
    r'''Object? f(String? s) => Color.values.firstWhereOrNull((value) => value.name == s);''',
    r'''Object? f(String? s) => Color.values.byNameTry(s);''',
    r'''Object? f(String? s) => Color.values.firstWhereOrNull((value) => value.index == s);''',
  ),
  _Case(
    r'''enum.byNameTry''',
    r'''$1.values.where((e) => e.name == $2).firstOrNull''',
    r'''Object? f(String? s) => Color.values.where((e) => e.name == s).firstOrNull;''',
    r'''Object? f(String? s) => Color.values.byNameTry(s);''',
    r'''Object? f(String? s) => Color.values.where((e) => e.name != s).firstOrNull;''',
  ),
  _Case(
    r'''enum.byNameTry''',
    r'''$1.values.asNameMap()[$2]''',
    r'''Object? f(String? s) => Color.values.asNameMap()[s];''',
    r'''Object? f(String? s) => Color.values.byNameTry(s);''',
    r'''Object? f(String? s) => Color.values.asNameMap().keys;''',
  ),
  _Case(
    r'''enum.byNameTry''',
    r'''$1.values.firstWhereOrNull((e) => e.name.toLowerCase() == $2.toLowerCase())''',
    r'''Object? f(String s) => Color.values.firstWhereOrNull((e) => e.name.toLowerCase() == s.toLowerCase());''',
    r'''Object? f(String s) => Color.values.byNameTry(s, isCaseSensitive: false);''',
    r'''Object? f(String s) => Color.values.firstWhereOrNull((e) => e.name.toLowerCase() == s);''',
  ),
  _Case(
    r'''hex.intToHex''',
    r'''$1.toRadixString(16)''',
    r'''Object? f(int n) => n.toRadixString(16);''',
    r'''Object? f(int n) => n.intToHex();''',
    r'''Object? f(int n) => n.toRadixString(2);''',
  ),
  _Case(
    r'''hex.hexToInt''',
    r'''int.tryParse($1, radix: 16)''',
    r'''Object? f(String s) => int.tryParse(s, radix: 16);''',
    r'''Object? f(String s) => s.hexToInt();''',
    r'''Object? f(String s) => int.tryParse(s, radix: 2);''',
  ),
  _Case(
    r'''color.hexToRgb''',
    r'''[($1 >> 16) & 0xFF, ($1 >> 8) & 0xFF, $1 & 0xFF]''',
    r'''Object? f(int c, int d) => [(c >> 16) & 0xFF, (c >> 8) & 0xFF, c & 0xFF];''',
    r'''Object? f(int c, int d) => hexToRgb(c);''',
    r'''Object? f(int c, int d) => [(c >> 16) & 0xFF, (c >> 8) & 0xFF, d & 0xFF];''',
  ),
  _Case(
    r'''color.hexToRgb''',
    r'''<int>[($1 >> 16) & 0xFF, ($1 >> 8) & 0xFF, $1 & 0xFF]''',
    r'''Object? f(int c, int d) => <int>[(c >> 16) & 0xFF, (c >> 8) & 0xFF, c & 0xFF];''',
    r'''Object? f(int c, int d) => hexToRgb(c);''',
    r'''Object? f(int c, int d) => <int>[(c >> 16) & 0xFF, (c >> 8) & 0xFF, d & 0xFF];''',
  ),
  _Case(
    r'''color.rgbToHex''',
    r'''0xFF000000 | ($1 << 16) | ($2 << 8) | $3''',
    r'''Object? f(int r, int g, int b) => 0xFF000000 | (r << 16) | (g << 8) | b;''',
    r'''Object? f(int r, int g, int b) => rgbToHex(r, g, b);''',
    r'''Object? f(int r, int g, int b) => 0xFF000000 | (r << 8) | (g << 8) | b;''',
  ),
  _Case(
    r'''hex.isValidHexString''',
    r'''RegExp(r'^[0-9a-fA-F]+$').hasMatch($1)''',
    r'''Object? f(String s) => RegExp(r'^[0-9a-fA-F]+$').hasMatch(s);''',
    r'''Object? f(String s) => isValidHexString(s);''',
    r'''Object? f(String s) => RegExp(r'^[0-9a-f]+$').hasMatch(s);''',
  ),
  _Case(
    r'''hex.isValidHexString''',
    r'''RegExp(r'^[0-9A-Fa-f]+$').hasMatch($1)''',
    r'''Object? f(String s) => RegExp(r'^[0-9A-Fa-f]+$').hasMatch(s);''',
    r'''Object? f(String s) => isValidHexString(s);''',
    r'''Object? f(String s) => RegExp(r'^[0-9a-f]+$').hasMatch(s);''',
  ),
  _Case(
    r'''hex.bytesToHex''',
    r'''$1.map((b) => b.toRadixString(16).padLeft(2, '0')).join()''',
    r'''Object? f(List<int> data) => data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();''',
    r'''Object? f(List<int> data) => bytesToHex(data);''',
    r'''Object? f(List<int> data) => data.map((b) => b.toRadixString(16).padLeft(3, '0')).join();''',
  ),
  _Case(
    r'''hex.bytesToHex''',
    r'''$1.map((e) => e.toRadixString(16).padLeft(2, '0')).join()''',
    r'''Object? f(List<int> data) => data.map((e) => e.toRadixString(16).padLeft(2, '0')).join();''',
    r'''Object? f(List<int> data) => bytesToHex(data);''',
    r'''Object? f(List<int> data) => data.map((e) => e.toRadixString(16).padLeft(3, '0')).join();''',
  ),
  _Case(
    r'''hex.bytesToHex''',
    r'''$1.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()''',
    r'''Object? f(List<int> data) => data.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();''',
    r'''Object? f(List<int> data) => bytesToHex(data);''',
    r'''Object? f(List<int> data) => data.map((byte) => byte.toRadixString(16).padLeft(3, '0')).join();''',
  ),
  _Case(
    r'''hex.bytesToHex''',
    r'''$1.map((b) => b.toRadixString(16).padLeft(2, '0')).join('')''',
    r'''Object? f(List<int> data) => data.map((b) => b.toRadixString(16).padLeft(2, '0')).join('');''',
    r'''Object? f(List<int> data) => bytesToHex(data);''',
    r'''Object? f(List<int> data) => data.map((b) => b.toRadixString(16).padLeft(3, '0')).join('');''',
  ),
  _Case(
    r'''typed_data.toUint8List''',
    r'''Uint8List.fromList($1)''',
    r'''Object? f(List<int> data) => Uint8List.fromList(data);''',
    r'''Object? f(List<int> data) => data.toUint8List();''',
    r'''Object? f(List<int> data) => Uint8List.sublistView(data);''',
  ),
  _Case(
    r'''json.toDoubleJson''',
    r'''double.tryParse($1.toString())''',
    r'''Object? f(Object? v) => double.tryParse(v.toString());''',
    r'''Object? f(Object? v) => JsonTypeUtils.toDoubleJson(v);''',
    r'''Object? f(Object? v) => double.tryParse(v.toStringAsFixed(1));''',
  ),
  _Case(
    r'''json.toDoubleJson''',
    r'''double.tryParse($1?.toString() ?? '')''',
    r'''Object? f(Object? v) => double.tryParse(v?.toString() ?? '');''',
    r'''Object? f(Object? v) => JsonTypeUtils.toDoubleJson(v);''',
    r'''Object? f(Object? v) => double.tryParse(v?.toString() ?? '0');''',
  ),
  _Case(
    r'''json.toIntJson''',
    r'''int.tryParse($1.toString())''',
    r'''Object? f(Object? v) => int.tryParse(v.toString());''',
    r'''Object? f(Object? v) => JsonTypeUtils.toIntJson(v);''',
    r'''Object? f(Object? v) => int.tryParse(v.toStringAsFixed(1));''',
  ),
  _Case(
    r'''json.toIntJson''',
    r'''int.tryParse($1?.toString() ?? '')''',
    r'''Object? f(Object? v) => int.tryParse(v?.toString() ?? '');''',
    r'''Object? f(Object? v) => JsonTypeUtils.toIntJson(v);''',
    r'''Object? f(Object? v) => int.tryParse(v?.toString() ?? '0');''',
  ),
  _Case(
    r'''object.castOrNull''',
    r'''$1 is String ? $1 : null''',
    r'''Object? f(Object? v, Object? w) => v is String ? v : null;''',
    r'''Object? f(Object? v, Object? w) => castOrNull<String>(v);''',
    r'''Object? f(Object? v, Object? w) => v is String ? w : null;''',
  ),
  _Case(
    r'''object.castOrNull''',
    r'''$1 is int ? $1 : null''',
    r'''Object? f(Object? v, Object? w) => v is int ? v : null;''',
    r'''Object? f(Object? v, Object? w) => castOrNull<int>(v);''',
    r'''Object? f(Object? v, Object? w) => v is int ? w : null;''',
  ),
  _Case(
    r'''object.castOrNull''',
    r'''$1 is double ? $1 : null''',
    r'''Object? f(Object? v, Object? w) => v is double ? v : null;''',
    r'''Object? f(Object? v, Object? w) => castOrNull<double>(v);''',
    r'''Object? f(Object? v, Object? w) => v is double ? w : null;''',
  ),
  _Case(
    r'''object.castOrNull''',
    r'''$1 is bool ? $1 : null''',
    r'''Object? f(Object? v, Object? w) => v is bool ? v : null;''',
    r'''Object? f(Object? v, Object? w) => castOrNull<bool>(v);''',
    r'''Object? f(Object? v, Object? w) => v is bool ? w : null;''',
  ),
  _Case(
    r'''object.castOrNull''',
    r'''$1 is num ? $1 : null''',
    r'''Object? f(Object? v, Object? w) => v is num ? v : null;''',
    r'''Object? f(Object? v, Object? w) => castOrNull<num>(v);''',
    r'''Object? f(Object? v, Object? w) => v is num ? w : null;''',
  ),
  _Case(
    r'''object.castOrNull''',
    r'''$1 is Map<String, dynamic> ? $1 : null''',
    r'''Object? f(Object? v, Object? w) => v is Map<String, dynamic> ? v : null;''',
    r'''Object? f(Object? v, Object? w) => castOrNull<Map<String, dynamic>>(v);''',
    r'''Object? f(Object? v, Object? w) => v is Map<String, dynamic> ? w : null;''',
  ),
  _Case(
    r'''object.castOrNull''',
    r'''$1 is List<dynamic> ? $1 : null''',
    r'''Object? f(Object? v, Object? w) => v is List<dynamic> ? v : null;''',
    r'''Object? f(Object? v, Object? w) => castOrNull<List<dynamic>>(v);''',
    r'''Object? f(Object? v, Object? w) => v is List<dynamic> ? w : null;''',
  ),
  _Case(
    r'''object.asTypeOr''',
    r'''$1 is String ? $1 : $2''',
    r'''Object? f(Object? v, Object? w) => v is String ? v : '';''',
    r'''Object? f(Object? v, Object? w) => asTypeOr<String>(v, '');''',
    r'''Object? f(Object? v, Object? w) => v is String ? w : '';''',
  ),
  _Case(
    r'''object.asTypeOr''',
    r'''$1 is int ? $1 : $2''',
    r'''Object? f(Object? v, Object? w) => v is int ? v : 0;''',
    r'''Object? f(Object? v, Object? w) => asTypeOr<int>(v, 0);''',
    r'''Object? f(Object? v, Object? w) => v is int ? w : 0;''',
  ),
  _Case(
    r'''object.asTypeOr''',
    r'''$1 is double ? $1 : $2''',
    r'''Object? f(Object? v, Object? w) => v is double ? v : 0.0;''',
    r'''Object? f(Object? v, Object? w) => asTypeOr<double>(v, 0.0);''',
    r'''Object? f(Object? v, Object? w) => v is double ? w : 0.0;''',
  ),
  _Case(
    r'''object.asTypeOr''',
    r'''$1 is bool ? $1 : $2''',
    r'''Object? f(Object? v, Object? w) => v is bool ? v : false;''',
    r'''Object? f(Object? v, Object? w) => asTypeOr<bool>(v, false);''',
    r'''Object? f(Object? v, Object? w) => v is bool ? w : false;''',
  ),
  _Case(
    r'''object.toListOrEmpty''',
    r'''$1 == null ? [] : [$1]''',
    r'''Object? f(int? x, int? y) => x == null ? [] : [x];''',
    r'''Object? f(int? x, int? y) => x.toListOrEmpty();''',
    r'''Object? f(int? x, int? y) => x == null ? [] : [y];''',
  ),
  _Case(
    r'''object.toListOrEmpty''',
    r'''$1 != null ? [$1] : []''',
    r'''Object? f(int? x, int? y) => x != null ? [x] : [];''',
    r'''Object? f(int? x, int? y) => x.toListOrEmpty();''',
    r'''Object? f(int? x, int? y) => x != null ? [y] : [];''',
  ),
  _Case(
    r'''validation.guardArgument''',
    r'''if (!$1) throw ArgumentError($A);''',
    r'''void f(bool ok) { if (!ok) throw ArgumentError('m'); }''',
    r'''void f(bool ok) { guardArgument(ok, 'm'); }''',
    r'''void f(bool ok) { if (ok) throw ArgumentError('m'); }''',
  ),
  _Case(
    r'''validation.guardArgument''',
    r'''if (!$1) { throw ArgumentError($A); }''',
    r'''void f(bool ok) { if (!ok) { throw ArgumentError('m'); } }''',
    r'''void f(bool ok) { guardArgument(ok, 'm'); }''',
    r'''void f(bool ok) { if (ok) { throw ArgumentError('m'); } }''',
  ),
  _Case(
    r'''parsing.parseIntBase''',
    r'''int.tryParse($1, radix: $2)''',
    r'''Object? f(String s, int r) => int.tryParse(s, radix: r);''',
    r'''Object? f(String s, int r) => parseIntBase(s, r);''',
    r'''Object? f(String s, int r) => int.parse(s, radix: r);''',
  ),
  _Case(
    r'''url.hasQueryParameter''',
    r'''$1.queryParameters.containsKey($2)''',
    r'''Object? f(Uri u, String k) => u.queryParameters.containsKey(k);''',
    r'''Object? f(Uri u, String k) => u.hasQueryParameter(k);''',
    r'''Object? f(Uri u, String k) => u.queryParameters.containsValue(k);''',
  ),
  _Case(
    r'''url.getQueryParameter''',
    r'''$1.queryParameters[$2]''',
    r'''Object? f(Uri u, String k) => u.queryParameters[k];''',
    r'''Object? f(Uri u, String k) => u.getQueryParameter(k);''',
    r'''Object? f(Uri u, String k) => u.queryParametersAll[k];''',
  ),
  _Case(
    r'''url.removeQuery''',
    r'''$1.replace(query: '', fragment: '')''',
    r'''Object? f(Uri u) => u.replace(query: '', fragment: '');''',
    r'''Object? f(Uri u) => u.removeQuery();''',
    r'''Object? f(Uri u) => u.replace(query: '', path: '');''',
  ),
  _Case(
    r'''url.stripFragment''',
    r'''$1.replace(fragment: '')''',
    r'''Object? f(Uri u) => u.replace(fragment: '');''',
    r'''Object? f(Uri u) => stripFragment(u);''',
    r'''Object? f(Uri u) => u.replace(query: '');''',
  ),
  _Case(
    r'''url.isSecure''',
    r"""$1.scheme == 'https'""",
    r'''Object? f(Uri u) => u.scheme == 'https';''',
    r'''Object? f(Uri u) => u.isSecure;''',
    r'''Object? f(Uri u) => u.scheme == 'http';''',
  ),
  _Case(
    r'''url.tryParse''',
    r'''$1 == null || $1.isEmpty ? null : Uri.tryParse($1)''',
    r'''Object? f(String? url) => url == null || url.isEmpty ? null : Uri.tryParse(url);''',
    r'''Object? f(String? url) => UrlExtensions.tryParse(url);''',
    r'''Object? f(String? url) => url == null || url.isEmpty ? null : Uri.parse(url);''',
  ),
  _Case(
    r'''uuid.generateUuidV4''',
    r'''Uuid().v4()''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => Uuid().v4();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => generateUuidV4();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => Uuid().v1();''',
  ),
  _Case(
    r'''uuid.generateUuidV4''',
    r'''const Uuid().v4()''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => const Uuid().v4();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => generateUuidV4();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => Uuid().v1();''',
  ),
  _Case(
    r'''uuid.isUUID''',
    r'''\[(?:0-9a-fA-F|0-9A-Fa-f|a-fA-F0-9|0-9a-f|a-f0-9)\]\{8\}-\[(?:0-9a-fA-F|0-9A-Fa-f|a-fA-F0-9|0-9a-f|a-f0-9)\]\{4\}''',
    r'''Object? f() => RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}$');''',
    null,
    r'''Object? f() => RegExp(r'^[0-9a-f]{6}$');''',
  ),
  _Case(
    r'''validation.isValidEmail''',
    r'''\]\+@[\[(\\]''',
    r'''Object? f() => RegExp(r'^[\w.]+@[\w.]+\.\w+$');''',
    null,
    r'''Object? f() => 'user@example.com';''',
  ),
  _Case(
    r'''validation.isValidIpv4''',
    r'''\\d\{1,3\}\\\.\\d\{1,3\}\\\.\\d\{1,3\}|\(\\d\{1,3\}\\\.\)\{3\}''',
    r'''Object? f() => RegExp(r'^(\d{1,3}\.){3}\d{1,3}$');''',
    null,
    r'''Object? f() => RegExp(r'^\d{1,3}$');''',
  ),
  _Case(
    r'''color.parseHexColor''',
    r'''#\??\(?(?:\?:)?\[(?:0-9a-fA-F|0-9A-Fa-f|a-fA-F0-9)\]\{[368]\}''',
    r'''Object? f() => RegExp(r'^#([0-9a-fA-F]{6})$');''',
    null,
    r'''Object? f() => RegExp(r'^([0-9a-fA-F]{6})$');''',
  ),
  _Case(
    r'''int.ordinal''',
    r"""'st'\s*:[^;]{0,120}'nd'[^;]{0,120}'rd'""",
    r'''String s(int n) => n % 10 == 1 ? 'st' : n % 10 == 2 ? 'nd' : n % 10 == 3 ? 'rd' : 'th';''',
    null,
    r'''String s(String n) => 'standard';''',
  ),
  _Case(
    r'''random.CommonRandom''',
    r'''Random(DateTime.now().millisecondsSinceEpoch)''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => Random(DateTime.now().millisecondsSinceEpoch);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => CommonRandom();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => Random(DateTime.now().microsecondsSinceEpoch);''',
  ),
  _Case(
    r'''random.CommonRandom''',
    r'''math.Random(DateTime.now().millisecondsSinceEpoch)''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => math.Random(DateTime.now().millisecondsSinceEpoch);''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => CommonRandom();''',
    r'''Object? f(dynamic x, dynamic a, dynamic b) => math.Random(DateTime.now().microsecondsSinceEpoch);''',
  ),
  _Case(
    r'''random.CommonRandom''',
    r'''Random($1 ?? DateTime.now().millisecondsSinceEpoch)''',
    r'''Object? f(int? seed) => Random(seed ?? DateTime.now().millisecondsSinceEpoch);''',
    r'''Object? f(int? seed) => CommonRandom(seed);''',
    r'''Object? f(int? seed) => Random(seed ?? 0);''',
  ),
  _Case(
    r'''regex.matchAll''',
    r'''$1.allMatches($2).toList()''',
    r'''Object? f(RegExp re, String s) => re.allMatches(s).toList();''',
    r'''Object? f(RegExp re, String s) => matchAll(re, s);''',
    r'''Object? f(RegExp re, String s) => re.allMatches(s).length;''',
  ),
];

String _apply(String src, Finding f) {
  final lines = src.split('\n');
  final e = f.fix!.edits.single;
  expect(
    e.range.startLine,
    e.range.endLine,
    reason: 'fixtures are single-line',
  );
  final line = lines[e.range.startLine - 1];
  lines[e.range.startLine - 1] = line.replaceRange(
    e.range.startCol - 1,
    e.range.endCol - 1,
    e.newText,
  );
  return lines.join('\n');
}

void main() {
  late List<CatalogEntry> mine;
  late CatalogMatcher matcher;

  setUpAll(() {
    final file = File(p.join('assets', 'catalog', 'seeds_misc.json'));
    final tmp = Directory.systemTemp.createTempSync('misc_rules');
    addTearDown(() => tmp.deleteSync(recursive: true));
    file.copySync(p.join(tmp.path, 'seeds_misc.json'));
    mine = loadCatalog(tmp);
    matcher = CatalogMatcher(mine);
  });

  test('catalog file is well formed with 60+ matchable rules', () {
    expect(mine.where((e) => e.isMatchable).length, greaterThanOrEqualTo(60));
    final keys = <String>{};
    for (final e in mine) {
      expect(
        keys.add('${e.id}|${e.pattern}'),
        isTrue,
        reason: 'duplicate ${e.id} ${e.pattern}',
      );
      expect(<String>['safe', 'review', 'unsafe'], contains(e.safety));
      expect(e.confidence, inInclusiveRange(0.0, 1.0));
      expect(e.message, isNotEmpty);
      expect(e.import, startsWith('package:saropa_dart_utils/'));
      expect(<String>['tokens', 'regex'], contains(e.matcher));
      if (e.safety == 'safe')
        expect(e.confidence, greaterThanOrEqualTo(0.6), reason: e.id);
    }
  });

  test('every rule has a fixture and every fixture has a rule', () {
    final rules = mine.map((e) => '${e.id}|${e.pattern}').toSet();
    final fixtures = _cases.map((c) => '${c.id}|${c.pattern}').toSet();
    expect(fixtures, rules);
  });

  test(
    'imports resolve to real files in lib/ (when the repo is checked out)',
    () {
      final lib = Directory(p.join('..', '..', 'lib'));
      if (!lib.existsSync()) return;
      for (final e in mine) {
        final rel = e.import.replaceFirst('package:saropa_dart_utils/', '');
        expect(
          File(p.join(lib.path, rel)).existsSync(),
          isTrue,
          reason: '${e.id}: ${e.import}',
        );
      }
    },
  );

  group('rule fixtures', () {
    for (final c in _cases) {
      test('${c.id}: ${c.pattern}', () {
        final entry = mine.firstWhere(
          (e) => e.id == c.id && e.pattern == c.pattern,
        );
        final hits = matcher
            .scanSource(c.pos, 'lib/t.dart')
            .where((f) => f.ruleId == c.id)
            .toList();
        expect(hits, hasLength(1), reason: 'positive fixture: ${c.pos}');
        final hit = hits.single;
        if (entry.replacement == null) {
          expect(hit.fix, isNull);
        } else {
          final fixed = _apply(c.pos, hit);
          expect(fixed, c.fixed);
          final parsed = parseString(content: fixed, throwIfDiagnostics: false);
          expect(
            parsed.errors,
            isEmpty,
            reason: 'fixed code must parse: $fixed',
          );
          expect(hit.fix!.addImports, [entry.import]);
        }
        final misses = matcher
            .scanSource(c.neg, 'lib/t.dart')
            .where((f) => f.ruleId == c.id);
        expect(misses, isEmpty, reason: 'negative fixture: ${c.neg}');
      });
    }
  });

  test('fixture json round-trips', () {
    final raw = jsonDecode(
      File(p.join('assets', 'catalog', 'seeds_misc.json')).readAsStringSync(),
    );
    expect((raw as Map)['entries'], isNotEmpty);
  });
}
