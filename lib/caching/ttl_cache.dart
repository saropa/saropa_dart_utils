import 'package:saropa_dart_utils/caching/cache_interface.dart';

/// TTL cache (expire after duration). Roadmap #195.
///
/// Implements [Cache] so it is swappable with the other eviction policies
/// behind that interface.
class TtlCache<K extends Object, V extends Object> implements Cache<K, V> {
  /// Creates a cache whose entries each expire [ttl] after being stored. [now]
  /// supplies the current time for stamping and checking expiry; it defaults to
  /// `DateTime.now` and can be overridden in tests to advance a virtual clock.
  /// Audited: 2026-06-12 11:26 EDT
  TtlCache(Duration ttl, {DateTime Function()? now}) : _ttl = ttl, _now = now ?? DateTime.now;

  final Duration _ttl;

  // The single time source for set and get, so that both sides of an expiry
  // comparison always come from the same clock.
  final DateTime Function() _now;

  /// Time-to-live for each entry; expired entries return null from [get].
  /// Audited: 2026-06-12 11:26 EDT
  Duration get ttl => _ttl;
  final Map<K, (V, DateTime)> _map = <K, (V, DateTime)>{};

  /// Returns the value for [key] if not expired, or null.
  /// Audited: 2026-06-12 11:26 EDT
  V? get(K key) {
    final (V, DateTime)? entry = _map[key];
    if (entry == null) return null;
    // Strictly after: an entry is still readable at the exact expiry instant.
    if (_now().isAfter(entry.$2)) {
      _map.remove(key);
      return null;
    }
    return entry.$1;
  }

  /// Stores [value] under [key] with a fresh expiry [ttl] from now.
  /// Audited: 2026-06-12 11:26 EDT
  void set(K key, V value) {
    // Overwriting replaces the old expiry, which is what refreshes a re-set key.
    _map[key] = (value, _now().add(_ttl));
  }

  /// Removes all entries.
  /// Audited: 2026-06-12 11:26 EDT
  void clear() => _map.clear();

  @override
  String toString() => 'TtlCache(ttl: $_ttl, length: ${_map.length})';
}
