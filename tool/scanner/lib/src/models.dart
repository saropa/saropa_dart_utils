/// Interchange records shared by every saropa_scan workstream.
///
/// JSON shape is defined in plans/scanner/ARCHITECTURE.md. Lines and columns
/// are 1-based. Edits are non-overlapping and applied bottom-up per file.
library;

/// A source range. All values are 1-based; [endCol] is exclusive-ish (the
/// column just after the last character, as reported by analyzer offsets).
class Range {
  const Range({
    required this.startLine,
    required this.startCol,
    required this.endLine,
    required this.endCol,
  });

  factory Range.fromJson(Map<String, dynamic> json) => Range(
        startLine: json['startLine'] as int,
        startCol: json['startCol'] as int,
        endLine: json['endLine'] as int,
        endCol: json['endCol'] as int,
      );

  final int startLine;
  final int startCol;
  final int endLine;
  final int endCol;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'startLine': startLine,
        'startCol': startCol,
        'endLine': endLine,
        'endCol': endCol,
      };

  /// True when this range shares any position with [other].
  bool overlaps(Range other) {
    if (endLine < other.startLine ||
        (endLine == other.startLine && endCol <= other.startCol)) {
      return false;
    }
    if (other.endLine < startLine ||
        (other.endLine == startLine && other.endCol <= startCol)) {
      return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      other is Range &&
      other.startLine == startLine &&
      other.startCol == startCol &&
      other.endLine == endLine &&
      other.endCol == endCol;

  @override
  int get hashCode => Object.hash(startLine, startCol, endLine, endCol);

  @override
  String toString() => '$startLine:$startCol-$endLine:$endCol';
}

/// A single text replacement in a file.
class Edit {
  const Edit({required this.file, required this.range, required this.newText});

  factory Edit.fromJson(Map<String, dynamic> json) => Edit(
        file: json['file'] as String,
        range: Range.fromJson(json['range'] as Map<String, dynamic>),
        newText: json['newText'] as String,
      );

  final String file;
  final Range range;
  final String newText;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'file': file,
        'range': range.toJson(),
        'newText': newText,
      };
}

/// A proposed fix: edits plus imports to add.
class Fix {
  const Fix({
    required this.safety,
    required this.edits,
    this.addImports = const <String>[],
    this.extra = const <String, dynamic>{},
  });

  factory Fix.fromJson(Map<String, dynamic> json) => Fix(
        extra: <String, dynamic>{
          for (final e in json.entries)
            if (!_fixKeys.contains(e.key)) e.key: e.value,
        },
        safety: json['safety'] as String,
        edits: ((json['edits'] as List<dynamic>?) ?? <dynamic>[])
            .map((e) => Edit.fromJson(e as Map<String, dynamic>))
            .toList(),
        addImports: ((json['addImports'] as List<dynamic>?) ?? <dynamic>[])
            .map((e) => e as String)
            .toList(),
      );

  /// `safe`, `review` or `unsafe`.
  final String safety;
  final List<Edit> edits;
  final List<String> addImports;

  /// Additive keys beyond the contract (`importSymbols`, `requiresUpgrade`, ...).
  final Map<String, dynamic> extra;

  static const Set<String> _fixKeys = <String>{'safety', 'edits', 'addImports'};

  Map<String, dynamic> toJson() => <String, dynamic>{
        'safety': safety,
        'edits': edits.map((e) => e.toJson()).toList(),
        'addImports': addImports,
        ...extra,
      };
}

/// Reference to another location (e.g. the other copies of a duplicate).
class Related {
  const Related({required this.file, required this.range});

  factory Related.fromJson(Map<String, dynamic> json) => Related(
        file: json['file'] as String,
        range: Range.fromJson(json['range'] as Map<String, dynamic>),
      );

  final String file;
  final Range range;

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'file': file, 'range': range.toJson()};
}

/// The single interchange record produced by every analysis.
class Finding {
  const Finding({
    required this.kind,
    required this.ruleId,
    required this.file,
    required this.range,
    required this.severity,
    required this.message,
    this.snippet = '',
    this.hash = '',
    this.fix,
    this.related = const <Related>[],
    this.confidence = 0.0,
    this.extra = const <String, dynamic>{},
  });

  factory Finding.fromJson(Map<String, dynamic> json) => Finding(
        extra: <String, dynamic>{
          for (final e in json.entries)
            if (!_findingKeys.contains(e.key)) e.key: e.value,
        },
        kind: json['kind'] as String,
        ruleId: json['ruleId'] as String,
        file: json['file'] as String,
        range: Range.fromJson(json['range'] as Map<String, dynamic>),
        severity: json['severity'] as String,
        message: json['message'] as String,
        snippet: (json['snippet'] as String?) ?? '',
        hash: (json['hash'] as String?) ?? '',
        fix: json['fix'] == null
            ? null
            : Fix.fromJson(json['fix'] as Map<String, dynamic>),
        related: ((json['related'] as List<dynamic>?) ?? <dynamic>[])
            .map((e) => Related.fromJson(e as Map<String, dynamic>))
            .toList(),
        confidence: ((json['confidence'] as num?) ?? 0).toDouble(),
      );

  /// `replaceable`, `duplicate`, `near-duplicate` or `wow:<name>`.
  final String kind;
  final String ruleId;

  /// Path relative to the scan root, `/` separated.
  final String file;
  final Range range;

  /// `info` or `warning`.
  final String severity;
  final String message;
  final String snippet;
  final String hash;
  final Fix? fix;
  final List<Related> related;
  final double confidence;

  /// Additive keys beyond the contract (`libmatch`, `needsUpgrade`,
  /// `corroboratedBy`, `cluster`, ...); kept verbatim through round trips.
  final Map<String, dynamic> extra;

  static const Set<String> _findingKeys = <String>{
    'kind', 'ruleId', 'file', 'range', 'severity', 'message', 'snippet', 'hash', 'fix', 'related', 'confidence',
  };

  Finding copyWith({double? confidence, Fix? fix, bool clearFix = false, String? severity, String? message, Map<String, dynamic>? extra}) =>
      Finding(
        kind: kind,
        ruleId: ruleId,
        file: file,
        range: range,
        severity: severity ?? this.severity,
        message: message ?? this.message,
        snippet: snippet,
        hash: hash,
        fix: clearFix ? null : (fix ?? this.fix),
        related: related,
        confidence: confidence ?? this.confidence,
        extra: extra ?? this.extra,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        ...extra,
        'kind': kind,
        'ruleId': ruleId,
        'file': file,
        'range': range.toJson(),
        'severity': severity,
        'message': message,
        'snippet': snippet,
        'hash': hash,
        'fix': fix?.toJson(),
        'related': related.map((e) => e.toJson()).toList(),
        'confidence': confidence,
      };

  /// Stable identity used by baselines: independent of line numbers.
  String get fingerprint => '$ruleId|$file|${hash.isEmpty ? snippet : hash}';
}

/// Baseline keys of [findings] that keep identical-shape occurrences apart.
///
/// `fingerprint` ignores positions, so two identical snippets in one file share
/// it. The n-th occurrence (by file position) of a fingerprint gets the key
/// `fingerprint#n` for n >= 2; the first keeps the plain fingerprint, so
/// baselines written before this change stay valid. Result is parallel to
/// [findings] (any order in, same order out).
List<String> occurrenceFingerprints(List<Finding> findings) {
  final order = List<int>.generate(findings.length, (i) => i)
    ..sort((a, b) {
      final x = findings[a], y = findings[b];
      final c = x.file.compareTo(y.file);
      if (c != 0) return c;
      final l = x.range.startLine.compareTo(y.range.startLine);
      return l != 0 ? l : x.range.startCol.compareTo(y.range.startCol);
    });
  final seen = <String, int>{};
  final out = List<String>.filled(findings.length, '');
  for (final i in order) {
    final fp = findings[i].fingerprint;
    final n = (seen[fp] ?? 0) + 1;
    seen[fp] = n;
    out[i] = n == 1 ? fp : '$fp#$n';
  }
  return out;
}

