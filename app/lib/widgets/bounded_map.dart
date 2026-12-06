// Pure Dart bounded insertion-ordered map helper (no dart:io).

/// Inserts [key] -> [value] into [cache], evicting oldest entries past [maxEntries].
/// When [refreshOrder] is true, updating an existing key moves it to most-recent.
void putBounded<K, V>(
  Map<K, V> cache,
  K key,
  V value, {
  int maxEntries = 256,
  bool refreshOrder = false,
}) {
  if (refreshOrder) cache.remove(key);
  if (!cache.containsKey(key) && cache.length >= maxEntries) {
    cache.remove(cache.keys.first);
  }
  cache[key] = value;
  while (cache.length > maxEntries) {
    cache.remove(cache.keys.first);
  }
}
