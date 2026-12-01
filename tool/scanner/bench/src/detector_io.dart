/// Running a detector command and reading its JSON findings. Shared by
/// `score_lib.dart` and `label.dart`.
///
/// Expected JSON (the shape of `scan --format json`; libmatch should follow it):
///   { "findings": [ {
///       "file": "lib/x.dart", "range": {"startLine": 3, "endLine": 9, ...},
///       "ruleId": "string.capitalize",
///       "member": "string/string_case_extensions.dart#StringCaseExtensions.capitalize", // optional
///       "similarity": 0.93,            // optional (falls back to "confidence")
///       "diverges": true | "divergences": [...],  // optional: differs from the library
///       "fix": { "safety": "safe|review|unsafe", "edits": [{"newText": "..."}],
///                "addImports": ["package:saropa_dart_utils/..."] } } ] }
/// A bare top-level JSON list of such objects is accepted too.
library;

import 'dart:convert';
import 'dart:io';

class Finding {
  Finding(this.raw) {
    final f = raw['file'] as String? ?? '';
    file = f;
    final r = (raw['range'] as Map?)?.cast<String, dynamic>() ?? const {};
    startLine = (r['startLine'] ?? raw['startLine'] ?? raw['line'] ?? 0) as int;
    endLine = (r['endLine'] ?? raw['endLine'] ?? startLine) as int;
    ruleId = (raw['ruleId'] ?? raw['rule'] ?? '') as String;
    member = (raw['member'] ?? raw['util'] ?? raw['libMember']) as String?;
    // libmatch keeps its evidence under `libmatch` (memberId `file#Container.name(params)`).
    final lm = (raw['libmatch'] as Map?)?.cast<String, dynamic>();
    final mid = lm?['memberId'] as String?;
    if (member == null && mid != null) {
      final paren = mid.indexOf('(');
      member = paren < 0 ? mid : mid.substring(0, paren);
    }
    final fix = (raw['fix'] as Map?)?.cast<String, dynamic>();
    safety = ((fix?['safety'] ?? raw['safety'] ?? raw['tier']) as String?)
        ?.toLowerCase();
    for (final e in (fix?['edits'] as List? ?? const [])) {
      final t = (e as Map)['newText'];
      if (t is String) newTexts.add(t);
    }
    for (final k in ['replacement', 'suggestedCall', 'call']) {
      final t = raw[k];
      if (t is String) newTexts.add(t);
    }
    for (final i in (fix?['addImports'] as List? ?? const [])) {
      imports.add('$i');
    }
    for (final i in (raw['imports'] as List? ?? const [])) {
      imports.add('$i');
    }
    final sim = raw['similarity'] ?? raw['score'] ?? raw['confidence'];
    similarity = sim is num ? sim.toDouble() : null;
    final d = raw['diverges'] ?? raw['divergences'] ?? raw['divergence'];
    diverges =
        d == true || (d is List && d.isNotEmpty) || (d is Map && d.isNotEmpty);
    message = raw['message'] as String? ?? '';
    snippet = raw['snippet'] as String? ?? '';
  }

  final Map<String, dynamic> raw;
  late String file;
  late int startLine, endLine;
  late String ruleId, message, snippet;
  String? member;
  String? safety;
  final List<String> newTexts = [];
  final List<String> imports = [];
  double? similarity;
  bool diverges = false;

  int get size => endLine - startLine + 1;
  bool get isSafe => safety == 'safe';
}

class RunResult {
  RunResult(
    this.findings,
    this.seconds,
    this.exitCode,
    this.error,
    this.command,
  );
  final List<Finding> findings;
  final double seconds;
  final int exitCode;
  final String? error; // null when the output parsed
  final List<String> command;
  bool get ok => error == null;
}

/// Splits a command line on whitespace, honouring simple '...' and "..." quotes.
List<String> splitCommand(String s) {
  final out = <String>[];
  final cur = StringBuffer();
  String? q;
  var any = false;
  for (final c in s.split('')) {
    if (q != null) {
      if (c == q) {
        q = null;
      } else {
        cur.write(c);
      }
    } else if (c == '"' || c == "'") {
      q = c;
      any = true;
    } else if (c.trim().isEmpty) {
      if (cur.isNotEmpty || any) out.add(cur.toString());
      cur.clear();
      any = false;
    } else {
      cur.write(c);
    }
  }
  if (cur.isNotEmpty || any) out.add(cur.toString());
  return out;
}

/// Runs [cmd] (placeholder `{root}` replaced, else the root is appended) and
/// parses its JSON. [workDir] is the working directory of the process.
Future<RunResult> runDetector(
  List<String> cmd,
  String root, {
  String? workDir,
}) async {
  final args = <String>[];
  var placed = false;
  for (final c in cmd) {
    if (c.contains('{root}')) {
      args.add(c.replaceAll('{root}', root));
      placed = true;
    } else {
      args.add(c);
    }
  }
  if (!placed) args.add(root);
  final sw = Stopwatch()..start();
  ProcessResult r;
  try {
    r = await Process.run(
      args.first,
      args.sublist(1),
      workingDirectory: workDir,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
  } on ProcessException catch (e) {
    return RunResult(
      const [],
      0,
      127,
      'cannot start ${args.first}: ${e.message}',
      args,
    );
  }
  final secs = sw.elapsedMilliseconds / 1000;
  final out = r.stdout as String;
  final i = out.indexOf(RegExp(r'[\[{]'));
  if (i < 0) {
    final err = (r.stderr as String).trim().split('\n').take(3).join(' | ');
    return RunResult(
      const [],
      secs,
      r.exitCode,
      'no JSON on stdout (exit ${r.exitCode}): $err',
      args,
    );
  }
  Object? j;
  try {
    j = jsonDecode(out.substring(i));
  } on FormatException catch (e) {
    return RunResult(
      const [],
      secs,
      r.exitCode,
      'bad JSON: ${e.message}',
      args,
    );
  }
  final list = j is List
      ? j
      : (j is Map ? (j['findings'] as List? ?? const []) : const []);
  final findings = <Finding>[];
  for (final f in list) {
    if (f is Map) {
      final fd = Finding(f.cast<String, dynamic>());
      // normalise the path relative to the scan root
      var p = fd.file.replaceAll('\\', '/');
      final rr = root.replaceAll('\\', '/').replaceAll(RegExp(r'/$'), '');
      if (p.startsWith('$rr/')) p = p.substring(rr.length + 1);
      if (p.startsWith('./')) p = p.substring(2);
      fd.file = p;
      findings.add(fd);
    }
  }
  return RunResult(findings, secs, r.exitCode, null, args);
}

/// Resolves the scanner executable: `--exe`, `$SAROPA_SCAN_EXE`, else
/// `dart run bin/saropa_scan.dart` from the scanner package directory.
({List<String> prefix, String workDir}) resolveScanner(String? exe) {
  final pkg = Directory.fromUri(Platform.script.resolve('../../')).path;
  final e = exe ?? Platform.environment['SAROPA_SCAN_EXE'];
  if (e != null && e.isNotEmpty) return (prefix: [e], workDir: pkg);
  return (prefix: ['dart', 'run', 'bin/saropa_scan.dart'], workDir: pkg);
}

/// Whitespace-insensitive form of a call for comparison.
String normCall(String s) {
  var t = s.trim();
  t = t.replaceAll(RegExp(r'\s+'), '');
  if (t.startsWith('return')) t = t.substring(6);
  if (t.startsWith('=>')) t = t.substring(2);
  if (t.endsWith(';')) t = t.substring(0, t.length - 1);
  return t;
}

/// True when [text] equals [expected] (modulo whitespace, `return`, `=>`, `;`),
/// also accepting a declaration prefix such as `final x = <expected>`.
bool callMatches(String text, String expected) {
  if (expected.isEmpty) return false;
  final a = normCall(text), b = normCall(expected);
  return a == b || a.endsWith('=$b') && !a.endsWith('==$b');
}
