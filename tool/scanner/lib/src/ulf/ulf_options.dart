/// Tunables of the Unified Logic Fingerprint hasher.
library;

class UlfOptions {
  const UlfOptions({
    this.minRecordTokens = 2,
    this.fvMinTokens = 4,
    this.window = 10,
    this.fuzzy = false,
    this.fuzzyMinTokens = 30,
    this.debugCanon = false,
    this.normalizeDecls = true,
    this.nullSwap = true,
    this.implicitThis = true,
  });

  /// Nodes with fewer meaningful tokens are hashed but not stored.
  final int minRecordTokens;

  /// Free-variable (hole) lists are stored for nodes with at least this many tokens.
  final int fvMinTokens;

  /// Longest contiguous statement window recorded (the whole block is always recorded).
  final int window;

  /// Compute per-node MinHash signatures (k=64) for large nodes.
  final bool fuzzy;
  final int fuzzyMinTokens;

  /// Keep a canonical text of every node (L1) for the collision test. Slow.
  final bool debugCanon;

  /// Drop `var`/`final` and declared types of locals/params from L1+.
  final bool normalizeDecls;

  /// `null == x` hashes like `x == null`.
  final bool nullSwap;

  /// In library extension members, unqualified `length` / `trim()` hash as `this.length`.
  final bool implicitThis;
}
