import 'package:saropa_dart_utils/num/num_more_extensions.dart' show isqrt;

/// Is prime (small numbers), prime factors. Roadmap #126–127.
///
/// Returns `true` if [n] is prime; `false` for any [n] below 2. Uses trial
/// division, so run time grows with the square root of [n].
/// Audited: 2026-06-12 11:26 EDT
bool isPrime(int n) {
  // Primes are >= 2; handle 2 (the only even prime) and reject other evens so
  // the trial-division loop can step by 2 over odd candidates only.
  if (n < 2) return false;
  if (n == 2) return true;
  if (n % 2 == 0) return false;
  // A composite n has a factor <= sqrt(n), so testing odd divisors up to the
  // integer square root is sufficient (and far cheaper than testing to n).
  // Computed once, outside the loop condition.
  final int limit = isqrt(n);
  // Stride 2: skip even candidates.
  for (int d = 3; d <= limit; d += 2) {
    if (n % d == 0) return false;
  }
  return true;
}

/// Prime factors (small numbers). Returns list of prime factors with multiplicity.
/// Audited: 2026-06-12 11:26 EDT
List<int> primeFactors(int n) {
  if (n <= 1) return <int>[];
  final List<int> out = <int>[];
  int x = n.abs();
  // Trial division: divide out each factor fully (the inner while) before moving
  // on, so factors are emitted with multiplicity and in ascending order. Once a
  // factor exceeds the running square root, any remainder above 1 is itself a
  // prime (it can have no smaller factor left) and is appended below.
  // The limit is cached and recomputed only when x shrinks, instead of taking a
  // square root on every iteration.
  int limit = isqrt(x);
  for (int d = 2; d <= limit; d++) {
    // Skip non-divisors early so the limit is left untouched for them.
    if (x % d != 0) continue;
    while (x % d == 0) {
      out.add(d);
      x ~/= d;
    }
    limit = isqrt(x);
  }
  if (x > 1) out.add(x);
  return out;
}
