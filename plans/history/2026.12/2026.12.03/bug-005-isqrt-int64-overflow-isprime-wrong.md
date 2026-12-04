# BUG-005: `isqrt()` / `_isqrt()` — overflow at `int` max returns a negative root; `isPrime(maxInt)` is `true`, `primeFactors(maxInt)` is `[maxInt]`

**File:** `lib/num/num_more_extensions.dart` and `lib/num/num_prime_utils.dart`
**Severity:** 🟡 Medium
**Category:** Edge Case
**Status:** Closed

<!-- Status values: Open → Investigating → Fix Ready → Closed -->

---

## Summary

`isqrt(9223372036854775807)` returns `-4611686018427387904` (should be `3037000499`). The private duplicate `_isqrt` in `num_prime_utils.dart` has the same defect, so `isPrime(9223372036854775807)` returns `true` (2^63-1 is composite: 7^2 * 73 * 127 * 337 * 92737 * 649657) and `primeFactors(9223372036854775807)` returns `[9223372036854775807]`.

---

## Attribution Evidence

```bash
grep -rn "isqrt" lib/
# lib/num/num_more_extensions.dart:170:int isqrt(int n) {
# lib/num/num_prime_utils.dart:11:  final int limit = _isqrt(n);
# lib/num/num_prime_utils.dart:19:int _isqrt(int n) {
# lib/num/num_prime_utils.dart:40:  for (int d = 2; d <= _isqrt(x); d++) {
```

`saropa_scan libmatch` (run on a renamed copy so the util package is not self-excluded) reported `lib/num/num_prime_utils.dart:20 lib.num.isqrt` as a verified byte-for-byte reimplementation of the public `isqrt`, which is how both copies were found.

---

## Reproduction

```dart
int isqrt(int n) { // verbatim from lib/num/num_more_extensions.dart:170
  if (n <= 0) return 0;
  int x = n;
  int y = (x + 1) >> 1;
  while (y < x) { x = y; y = (x + n ~/ x) >> 1; }
  return x;
}

void main() {
  print(isqrt(9223372036854775807)); // ACTUAL: -4611686018427387904 — EXPECTED: 3037000499
  print(isPrime(9223372036854775807)); // ACTUAL: true — EXPECTED: false
  print(primeFactors(9223372036854775807)); // ACTUAL: [9223372036854775807] — EXPECTED: [7, 7, 73, 127, 337, 92737, 649657]
}
```

**Frequency:** Always for `n == 9223372036854775807` on the 64-bit VM (the only `n` where `x + 1` wraps). Verified on Dart 3.9.4.

---

## Expected vs Actual

| | Behavior |
|---|---|
| **Expected** | `isqrt(maxInt) == 3037000499`; `isPrime(maxInt) == false`; full factorisation. |
| **Actual** | Negative root; the `for (d = 3; d <= limit; ...)` loop never runs, so the primality test degrades to "odd => prime". |

---

## Root Cause

```dart
// lib/num/num_more_extensions.dart ~line 170-178 (identical body at lib/num/num_prime_utils.dart ~line 19-28)
int x = n;
int y = (x + 1) >> 1;   // x + 1 wraps to int min when n == maxInt, >> 1 gives -2^62
while (y < x) {         // -2^62 < maxInt: enters, x becomes negative, loop converges on a negative value
```

---

## Impact

- Silent wrong answer on the single largest `int`; a "bool isPrime" returning `true` for a composite is the worst failure mode for a primality helper.
- Two copies of the same defect: fixing only the public one leaves `isPrime`/`primeFactors` broken. `primeFactors` also re-evaluates `_isqrt(x)` on every loop iteration.

---

## Suggested Fix

```dart
// Start from a value that cannot overflow: int y = (n >> 1) + 1;  // n/2+1 >= sqrt(n) for n >= 1
// and make num_prime_utils.dart call the public isqrt() (delete the private copy);
// hoist the isqrt out of the primeFactors loop condition.
```

Do not change public signatures.

---

## Missing Tests

```dart
group('isqrt boundaries', () {
  test('should return 3037000499 for the maximum 64-bit int', () {
    expect(isqrt(9223372036854775807), equals(3037000499));
  });
  test('isPrime and primeFactors should handle the maximum int', () {
    expect(isPrime(9223372036854775807), isFalse);
    expect(primeFactors(9223372036854775807), equals(<int>[7, 7, 73, 127, 337, 92737, 649657]));
  });
});
```

(Guard with a VM-only test tag: on the web `int` is a double and the constant is not representable.)

---

## Changes Made

- `isqrt` starts Newton at `n - n ~/ 2` (no `n + 1` overflow) and halves with `~/ 2` instead of `>> 1` (32-bit on the web).
- The private `_isqrt` in `num_prime_utils.dart` is removed; `isPrime` and `primeFactors` call `isqrt`, and `primeFactors` recomputes the limit only when the remaining value shrinks.
- Tests: `test/num/num_more_extensions_test.dart`, `test/num/num_prime_factorial_modulo_lerp_test.dart`.

---

## Commits

- `6975d5b` (fix, tests, CHANGELOG)

---

## Environment

- saropa_dart_utils version: 2.0.0
- Dart SDK version: 3.9.4 (VM, 64-bit; reproduced on isolated copies of the two lib files)
- Triggering input / call site: `isqrt(9223372036854775807)`, `isPrime(9223372036854775807)`
