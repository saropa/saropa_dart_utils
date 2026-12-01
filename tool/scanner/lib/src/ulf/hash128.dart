/// 128-bit non-cryptographic mixing on two independent 64-bit lanes.
///
/// Dart VM ints are 64-bit and wrap on overflow, so every operation here is
/// allocation free. Lane A is a multiply/xorshift chain (murmur-like); lane B
/// uses a different constant, a rotation and a different shift, so a collision
/// needs both lanes to collide.
library;

const int kLaneAInit = 0x243F6A8885A308D3;
const int kLaneBInit = 0x13198A2E03707344;
const int _ca = -0x61c8864680b583eb; // 0x9E3779B97F4A7C15
const int _cb = -0x3d4d51c2d82b14b1; // 0xC2B2AE3D27D4EB4F
const int _cc = 0x165667B19E3779F9;

@pragma('vm:prefer-inline')
int mixA(int h, int x) {
  h = (h ^ x) * _ca;
  return h ^ (h >>> 32);
}

@pragma('vm:prefer-inline')
int mixB(int h, int x) {
  h = ((h << 23) | (h >>> 41)) ^ (x * _cc);
  h *= _cb;
  return h ^ (h >>> 29);
}

/// Final avalanche for lane A.
@pragma('vm:prefer-inline')
int finA(int h) {
  h ^= h >>> 33;
  h *= _ca;
  h ^= h >>> 29;
  return h;
}

/// Final avalanche for lane B.
@pragma('vm:prefer-inline')
int finB(int h) {
  h ^= h >>> 31;
  h *= _cb;
  h ^= h >>> 27;
  return h;
}

/// FNV-1a style 64-bit string hash (allocation free).
int hashString(String s, [int seed = 0xcbf29ce484222325]) {
  var h = seed;
  for (var i = 0; i < s.length; i++) {
    h = (h ^ s.codeUnitAt(i)) * 0x100000001b3;
  }
  return finA(h);
}
