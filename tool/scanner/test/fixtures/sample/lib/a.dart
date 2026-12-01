// Fixture: code that duplicates saropa_dart_utils helpers.
import 'dart:core';

String cap(String s) {
  return s[0].toUpperCase() + s.substring(1);
}

bool sameDay(DateTime a, DateTime b) {
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

String pre(String name, String prefix) =>
    name.startsWith(prefix) ? name : prefix + name;

List<int> addAll(List<int> out, int? v) {
  if (v != null) out.add(v);
  return out;
}

int? lastOf(List<int> xs) => xs.isNotEmpty ? xs.last : null;

String safe(String? v) => v ?? '';

bool ign(String a, String b) {
  // saropa_scan:ignore string.containsIgnoreCase
  return a.toLowerCase().contains(b.toLowerCase());
}

bool noMatch(List<int> xs) => xs.isEmpty;

int count(List<int> xs) => xs.where((x) => x > 1).length;
