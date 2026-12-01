/// Applies a `verification.json` report to loaded catalog entries so `safe` is
/// earned: diverging or unverified-but-verifiable `safe` rules become `review`;
/// verified ones are annotated. Never upgrades a rule.
library;

import 'dart:convert';
import 'dart:io';

import '../catalog/catalog.dart';

/// Outcome of [applyVerificationDetailed].
class AppliedVerification {
  AppliedVerification(this.entries, this.downgraded, this.verified, this.unverifiable);

  final List<CatalogEntry> entries;

  /// `ruleId|pattern` of safe entries downgraded to review, with the reason.
  final Map<String, String> downgraded;

  /// `ruleId|pattern` of safe entries confirmed by the report.
  final List<String> verified;

  /// Safe entries the report cannot verify (kept `safe` unless `strict`).
  final List<String> unverifiable;
}

/// Reads a report written by `verifyCatalog`; null when missing/invalid.
Map<String, dynamic>? loadVerificationReport(File file) {
  if (!file.existsSync()) return null;
  try {
    final Object? j = jsonDecode(file.readAsStringSync());
    return j is Map<String, dynamic> && j['rules'] is Map ? j : null;
  } on Object {
    return null;
  }
}

String _note(String existing, String add) => existing.isEmpty ? add : '$existing $add';

/// Returns [catalog] with safety adjusted per [report] (the decoded JSON).
///
/// * `safe` + diverged/error -> `review`, notes say why.
/// * `safe` + absent from the report (stale report, new rule) -> `review`.
/// * `safe` + verified -> stays `safe`, notes record the sample count.
/// * `safe` + unverifiable -> stays `safe` (cannot be checked) unless
///   [strict], noted either way.
/// * `review`/`unsafe` entries are never upgraded.
List<CatalogEntry> applyVerification(List<CatalogEntry> catalog, Map<String, dynamic> report, {bool strict = false}) =>
    applyVerificationDetailed(catalog, report, strict: strict).entries;

/// Like [applyVerification] but also reports what changed.
AppliedVerification applyVerificationDetailed(List<CatalogEntry> catalog, Map<String, dynamic> report, {bool strict = false}) {
  final Map<String, dynamic> rules = (report['rules'] as Map<String, dynamic>?) ?? <String, dynamic>{};
  final Map<String, String> downgraded = <String, String>{};
  final List<String> verified = <String>[];
  final List<String> unverifiable = <String>[];
  final List<CatalogEntry> out = <CatalogEntry>[];

  for (final CatalogEntry e in catalog) {
    if (e.safety != 'safe') {
      out.add(e);
      continue;
    }
    final String key = '${e.id}|${e.pattern}';
    final Map<String, dynamic>? rule = rules[e.id] as Map<String, dynamic>?;
    Map<String, dynamic>? pat;
    if (rule != null) {
      for (final Object? p in (rule['patterns'] as List<dynamic>? ?? <dynamic>[])) {
        if (p is Map<String, dynamic> && p['pattern'] == e.pattern) pat = p;
      }
    }
    String? downgrade;
    String? annotation;
    if (pat == null) {
      // Entries that cannot be template-verified (no replacement / regex) are
      // unverifiable by nature, not "missing".
      final bool verifiable = e.matcher == 'tokens' && e.replacement != null;
      if (verifiable) {
        downgrade = 'not present in verification report (re-run verifyCatalog)';
      } else {
        unverifiable.add(key);
        annotation = 'Not auto-verifiable (no token template).';
        if (strict) downgrade = 'unverifiable and strict mode is on';
      }
    } else {
      switch (pat['status']) {
        case 'verified':
          verified.add(key);
          annotation = 'Verified equivalent on ${pat['samples']} synthesised samples.';
        case 'diverged':
          final List<dynamic> d = (pat['divergences'] as List<dynamic>? ?? <dynamic>[]);
          final String ex = d.isEmpty ? '' : ' e.g. ${jsonEncode((d.first as Map)['input'])}: original ${(d.first as Map)['original']} vs replacement ${(d.first as Map)['replacement']}';
          downgrade = 'diverges from the original on ${pat['divergedCount'] ?? d.length} sample(s);$ex';
        case 'error':
          downgrade = 'verification harness failed: ${pat['reason']}';
        default:
          unverifiable.add(key);
          annotation = 'Not auto-verifiable: ${pat['reason'] ?? 'unknown'}.';
          if (strict) downgrade = 'unverifiable and strict mode is on';
      }
    }
    if (downgrade != null) {
      downgraded[key] = downgrade;
      out.add(_copy(e, safety: 'review', notes: _note(e.notes, 'Downgraded from safe: $downgrade')));
    } else {
      out.add(annotation == null ? e : _copy(e, notes: _note(e.notes, annotation)));
    }
  }
  return AppliedVerification(out, downgraded, verified, unverifiable);
}

CatalogEntry _copy(CatalogEntry e, {String? safety, String? notes}) => CatalogEntry(
      id: e.id,
      util: e.util,
      import: e.import,
      pattern: e.pattern,
      replacement: e.replacement,
      receiverType: e.receiverType,
      confidence: e.confidence,
      safety: safety ?? e.safety,
      notes: notes ?? e.notes,
      matcher: e.matcher,
      message: e.message,
    );
