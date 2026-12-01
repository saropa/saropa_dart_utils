/// Number helpers.
library;

/// Share of [part] in [total], guarding zero.
num share(num total, num part) {
  // DEMO: expect num.percentageOf
  return total == 0 ? 0 : part / total;
}

/// True when [x] has no fractional part.
bool whole(double x) {
  // DEMO: expect num.isInteger
  return x == x.roundToDouble();
}

/// Linear blend between two values.
double blend(double a, double b, double t) {
  // DEMO: expect num.lerp
  return a + (b - a) * t;
}

/// NEGATIVE: clamps to a positive floor of 1, not clampNonNegative.
int atLeastOne(int n) {
  // DEMO: negative
  return n < 1 ? 1 : n;
}
