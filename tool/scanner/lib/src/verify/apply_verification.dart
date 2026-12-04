/// Applies a `verification.json` report to loaded catalog entries so `safe` is
/// earned. POLICY (owner decision): by default ([strict] = true) only rules
/// proven `verified` or `verified-extracted` stay `safe`; unverified, errored
/// and missing-from-report rules become `review` ("safe not proven: <reason>").
/// Diverged rules are ALWAYS downgraded. Opting out (`strict: false`, config
/// `strictVerification: false`, CLI `--lenient-verification`) keeps `safe` for
/// merely unverifiable rules. Never upgrades a rule.
library;

import 'dart:convert';
import 'dart:io';

import '../catalog/catalog.dart';

/// Outcome of [applyVerificationDetailed].
class AppliedVerification {
  AppliedVerification(
    this.entries,
    this.downgraded,
    this.verified,
    this.unverifiable, {
    this.unprovenDowngraded = const <String>[],
  });

  final List<CatalogEntry> entries;

  /// `ruleId|pattern` of safe entries downgraded to review, with the reason.
  final Map<String, String> downgraded;

  /// `ruleId|pattern` of safe entries confirmed by the report.
  final List<String> verified;

  /// Safe entries the report cannot verify (kept `safe` only when lenient).
  final List<String> unverifiable;

  /// Subset of [downgraded] keys downgraded only because safety was not proven
  /// (unverifiable/error/absent), as opposed to a proven divergence.
  final List<String> unprovenDowngraded;

  /// Safe entries whose safety is proven (verified or verified-extracted).
  int get safeProven => verified.length;

  /// Safe entries downgraded to review because safety was not proven.
  int get safeUnprovenDowngraded => unprovenDowngraded.length;

  /// Safe entries kept `safe` although unproven (lenient mode only).
  int get safeUnprovenKept =>
      unverifiable.length -
      unprovenDowngraded.where(unverifiable.contains).length;

  /// Footer line for `catalog --list` / doctor output.
  String get summaryLine {
    final StringBuffer b = StringBuffer('$safeProven safe rule(s) proven');
    if (safeUnprovenDowngraded > 0)
      b.write(
        '; $safeUnprovenDowngraded safe rule(s) downgraded to review (unverified)',
      );
    if (safeUnprovenKept > 0)
      b.write(
        '; $safeUnprovenKept safe rule(s) kept safe UNVERIFIED (lenient verification)',
      );
    final int div = downgraded.length - safeUnprovenDowngraded;
    if (div > 0) b.write('; $div downgraded (diverged)');
    return b.toString();
  }
}

/// Statuses that prove a rule equivalent (executed against real code).
const Set<String> provenStatuses = <String>{'verified', 'verified-extracted'};

/// Policy decision for one `safe` rule: should it stay `safe`?
/// [status] is the report status (null = absent from the report) and
/// [verifiable] whether the entry has a token template at all. Returns null to
/// keep `safe`, else the downgrade reason.
String? safeDowngradeReason({
  required String? status,
  String? reason,
  required bool verifiable,
  bool strict = true,
}) {
  if (status != null && provenStatuses.contains(status)) return null;
  if (status == 'diverged') return 'diverges from the original';
  if (status == 'error')
    return 'safe not proven: verification harness failed: ${reason ?? 'unknown'}';
  if (status == null && verifiable)
    return 'safe not proven: not present in verification report (re-run verifyCatalog)';
  // unverifiable (or no template at all)
  if (strict)
    return 'safe not proven: ${status == null ? 'no token template to verify' : (reason ?? 'unverifiable')}';
  return null;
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

String _note(String existing, String add) =>
    existing.isEmpty ? add : '$existing $add';

/// Returns [catalog] with safety adjusted per [report] (the decoded JSON).
///
/// * `safe` + diverged/error -> `review`, notes say why (always).
/// * `safe` + absent from the report (stale report, new rule) -> `review`.
/// * `safe` + verified / verified-extracted -> stays `safe`, notes record the sample count.
/// * `safe` + unverifiable -> `review` ("safe not proven: <reason>") by default;
///   stays `safe` only when `strict: false`, noted either way.
/// * `review`/`unsafe` entries are never upgraded.
List<CatalogEntry> applyVerification(
  List<CatalogEntry> catalog,
  Map<String, dynamic> report, {
  bool strict = true,
}) =>
    applyVerificationDetailed(catalog, report, strict: strict).entries;

/// Like [applyVerification] but also reports what changed.
AppliedVerification applyVerificationDetailed(
  List<CatalogEntry> catalog,
  Map<String, dynamic> report, {
  bool strict = true,
}) {
  final Map<String, dynamic> rules =
      (report['rules'] as Map<String, dynamic>?) ?? <String, dynamic>{};
  final Map<String, String> downgraded = <String, String>{};
  final List<String> verified = <String>[];
  final List<String> unverifiable = <String>[];
  final List<String> unprovenDowngraded = <String>[];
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
      for (final Object? p
          in (rule['patterns'] as List<dynamic>? ?? <dynamic>[])) {
        if (p is Map<String, dynamic> && p['pattern'] == e.pattern) pat = p;
      }
    }
    String? downgrade;
    String? annotation;
    bool unproven = false;
    if (pat == null) {
      final bool verifiable = e.matcher == 'tokens' && e.replacement != null;
      downgrade = safeDowngradeReason(
        status: null,
        verifiable: verifiable,
        strict: strict,
      );
      if (verifiable) {
        unproven = downgrade != null;
      } else {
        unverifiable.add(key);
        annotation = 'Not auto-verifiable (no token template).';
        unproven = downgrade != null;
      }
    } else {
      final String status = '${pat['status']}';
      switch (status) {
        case 'verified' || 'verified-extracted':
          verified.add(key);
          annotation = status == 'verified'
              ? 'Verified equivalent on ${pat['samples']} synthesised samples.'
              : 'Verified equivalent on ${pat['samples']} synthesised samples against the extracted member source (not the whole library).';
        case 'diverged':
          final List<dynamic> d =
              (pat['divergences'] as List<dynamic>? ?? <dynamic>[]);
          final String ex = d.isEmpty
              ? ''
              : ' e.g. ${jsonEncode((d.first as Map)['input'])}: original ${(d.first as Map)['original']} vs replacement ${(d.first as Map)['replacement']}';
          downgrade =
              'diverges from the original on ${pat['divergedCount'] ?? d.length} sample(s);$ex';
        case 'error':
          downgrade = safeDowngradeReason(
            status: 'error',
            reason: '${pat['reason']}',
            verifiable: true,
            strict: strict,
          );
          unproven = true;
        default:
          unverifiable.add(key);
          annotation = 'Not auto-verifiable: ${pat['reason'] ?? 'unknown'}.';
          downgrade = safeDowngradeReason(
            status: 'unverifiable',
            reason: '${pat['reason'] ?? 'unverifiable'}',
            verifiable: true,
            strict: strict,
          );
          unproven = downgrade != null;
      }
    }
    if (downgrade != null) {
      downgraded[key] = downgrade;
      if (unproven) unprovenDowngraded.add(key);
      out.add(
        _copy(
          e,
          safety: 'review',
          notes: _note(
            e.notes,
            downgrade.startsWith('safe not proven')
                ? downgrade
                : 'Downgraded from safe: $downgrade',
          ),
        ),
      );
    } else {
      out.add(
        annotation == null ? e : _copy(e, notes: _note(e.notes, annotation)),
      );
    }
  }
  return AppliedVerification(
    out,
    downgraded,
    verified,
    unverifiable,
    unprovenDowngraded: unprovenDowngraded,
  );
}

CatalogEntry _copy(CatalogEntry e, {String? safety, String? notes}) =>
    CatalogEntry(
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
      guards: e.guards,
      needsResolve: e.needsResolve,
      resolvedConfidence: e.resolvedConfidence,
      // Verification only changes safety/notes; dropping the reason here would
      // strip "Why:" from every finding of a verified or downgraded rule.
      why: e.why,
    );
