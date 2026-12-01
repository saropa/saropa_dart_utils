/// SHA-256 and canonical-JSON helpers shared by the provenance layer.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Hex SHA-256 of [bytes].
String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

/// Hex SHA-256 of the UTF-8 encoding of [s].
String sha256OfString(String s) => sha256Hex(utf8.encode(s));

/// Canonical JSON: object keys sorted by code unit (recursively), no
/// insignificant whitespace, UTF-8 when encoded. Only null/bool/int/String/
/// List/Map are allowed (no doubles: they have no portable canonical form).
String canonicalJson(Object? v) {
  final StringBuffer b = StringBuffer();
  _canon(v, b);
  return b.toString();
}

void _canon(Object? v, StringBuffer b) {
  if (v == null || v is bool || v is int || v is String) {
    b.write(jsonEncode(v));
  } else if (v is List) {
    b.write('[');
    for (int i = 0; i < v.length; i++) {
      if (i > 0) b.write(',');
      _canon(v[i], b);
    }
    b.write(']');
  } else if (v is Map) {
    final List<String> keys = v.keys.map((Object? k) => '$k').toList()..sort();
    b.write('{');
    for (int i = 0; i < keys.length; i++) {
      if (i > 0) b.write(',');
      b.write(jsonEncode(keys[i]));
      b.write(':');
      _canon(v[keys[i]], b);
    }
    b.write('}');
  } else {
    throw ArgumentError('Unsupported type in canonical JSON: ${v.runtimeType}');
  }
}

/// `sha256:<hex>` digest of the canonical JSON of [v].
String digestOf(Object? v) => 'sha256:${sha256OfString(canonicalJson(v))}';
