// Deterministic non-cryptographic FNV-1a hashes for cache keys and stable ordering.

const int _fnv1a64Offset = 0xcbf29ce484222325;
const int _fnv1a64Prime = 0x100000001b3;
const int _fnv1a32Offset = 2166136261;
const int _fnv1a32Prime = 16777619;
const int _mask32 = 4294967295;

/// Non-negative 63-bit FNV-1a hash of [text]'s UTF-16 code units.
int fnv1a64(String text) {
  var hash = _fnv1a64Offset;
  for (final c in text.codeUnits) {
    hash = (hash ^ c) * _fnv1a64Prime;
  }
  return hash & 0x7fffffffffffffff;
}

/// Unsigned 32-bit FNV-1a hash of [text]'s UTF-16 code units, optionally seeded.
int fnv1a32(String text, {int seed = 0}) {
  var hash = (_fnv1a32Offset ^ seed) & _mask32;
  for (var i = 0; i < text.length; i++) {
    hash ^= text.codeUnitAt(i);
    hash = (hash * _fnv1a32Prime) & _mask32;
  }
  return hash;
}
