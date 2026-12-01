/// Columnar (struct-of-arrays) storage for indexed nodes. Typed lists keep the
/// per-node cost near ~110 bytes with no per-node objects.
library;

import 'dart:typed_data';

/// Number of abstraction levels (L0 exact .. L3 pure shape).
const int kLevels = 4;

/// Growable typed int list (doubling, no boxing).
class IntBuf {
  IntBuf([int cap = 1024]) : _a = Int32List(cap);
  Int32List _a;
  int length = 0;
  int operator [](int i) => _a[i];
  void operator []=(int i, int v) => _a[i] = v;
  void add(int v) {
    if (length == _a.length) _grow(length + 1);
    _a[length++] = v;
  }

  void _grow(int need) {
    var c = _a.length * 2;
    while (c < need) {
      c *= 2;
    }
    final n = Int32List(c)..setRange(0, length, _a);
    _a = n;
  }

  int get bytes => _a.lengthInBytes;
}

class LongBuf {
  LongBuf([int cap = 1024]) : _a = Int64List(cap);
  Int64List _a;
  int length = 0;
  int operator [](int i) => _a[i];
  void operator []=(int i, int v) => _a[i] = v;
  void add(int v) {
    if (length == _a.length) {
      final n = Int64List(_a.length * 2)..setRange(0, length, _a);
      _a = n;
    }
    _a[length++] = v;
  }

  int get bytes => _a.lengthInBytes;
}

/// Node kinds that carry special meaning outside the hasher.
const int kKindSeq = 1; // synthetic statement-window record

class NodeTable {
  final IntBuf file = IntBuf();
  final IntBuf start = IntBuf();
  final IntBuf end = IntBuf();

  /// Nearest recorded ancestor (post-order fix-up); for SEQ windows the
  /// right-extension window (or the block). -1 for roots.
  final IntBuf parent = IntBuf();

  /// SEQ only: left-extension window (i-1..j), else -1.
  final IntBuf parent2 = IntBuf();
  final IntBuf tokens = IntBuf();
  final IntBuf kind = IntBuf();
  final IntBuf depth = IntBuf();
  final IntBuf fvOff = IntBuf();
  final IntBuf fvCnt = IntBuf();

  /// Packed (lo,hi) per level: index = node*kLevels+L.
  final LongBuf hLo = LongBuf(4096);
  final LongBuf hHi = LongBuf(4096);

  /// Bit 0: library corpus.
  final IntBuf flags = IntBuf();

  /// Free-variable pool: pairs (nameId, offset<<2|flags).
  final IntBuf fvPool = IntBuf(4096);

  int get length => file.length;

  /// Drops every node (keeps the allocated buffers). Used by one-file scratch corpora.
  void clear() {
    for (final b in <IntBuf>[
      file,
      start,
      end,
      parent,
      parent2,
      tokens,
      kind,
      depth,
      fvOff,
      fvCnt,
      flags,
      fvPool,
    ]) {
      b.length = 0;
    }
    hLo.length = 0;
    hHi.length = 0;
  }

  int add({
    required int f,
    required int s,
    required int e,
    required int tok,
    required int k,
    required int fl,
    required int fo,
    required int fc,
    required int p2,
  }) {
    final i = file.length;
    file.add(f);
    start.add(s);
    end.add(e);
    parent.add(-1);
    parent2.add(p2);
    tokens.add(tok);
    kind.add(k);
    depth.add(0);
    fvOff.add(fo);
    fvCnt.add(fc);
    flags.add(fl);
    return i;
  }

  void setHash(int node, int level, int lo, int hi) {
    // appended in order by the hasher: node*kLevels + level
    hLo.add(lo);
    hHi.add(hi);
  }

  int lo(int node, int level) => hLo[node * kLevels + level];
  int hi(int node, int level) => hHi[node * kLevels + level];
  bool isLib(int node) => (flags[node] & 1) != 0;

  int get bytes =>
      file.bytes +
      start.bytes +
      end.bytes +
      parent.bytes +
      parent2.bytes +
      tokens.bytes +
      kind.bytes +
      depth.bytes +
      fvOff.bytes +
      fvCnt.bytes +
      hLo.bytes +
      hHi.bytes +
      flags.bytes +
      fvPool.bytes;
}
