// Feature 6: redundant local helper detection. Finds project-local functions
// whose whole body reimplements a util, flags the function, proposes deleting
// it and redirecting callers to the util.
// CLI: saropa_scan helpers [--fix]
import 'common.dart';

/// A body shape that a util replaces. In [bodyPattern] / [replacement],
/// `$0` = first parameter. Bodies are normalised (whitespace removed,
/// `return`/`;` stripped, params renamed) before matching.
class HelperRule {
  const HelperRule(this.id, this.bodyPattern, this.replacement, this.importUri, {this.paramCount = 1, this.safety = 'review'});
  final String id;
  final String bodyPattern; // regex over normalised body
  final String replacement; // e.g. `$0.isNullOrEmpty`
  final String importUri;
  final int paramCount;
  final String safety;
}

const String _s = 'package:saropa_dart_utils/string/string_extensions.dart';

/// Built-in rules (seed set; WS-A's catalog supersedes when available).
final List<HelperRule> builtinHelperRules = <HelperRule>[
  const HelperRule('string.isNullOrEmpty', r'^\$0==null\|\|\$0\.isEmpty$', r'$0.isNullOrEmpty', _s, safety: 'safe'),
  const HelperRule('string.isNotNullOrEmpty', r'^\$0!=null&&\$0\.isNotEmpty$', r'$0.isNotNullOrEmpty', _s, safety: 'safe'),
  const HelperRule('string.isNotNullOrEmpty', r'^\$0!=null&&!\$0\.isEmpty$', r'$0.isNotNullOrEmpty', _s, safety: 'safe'),
  const HelperRule('string.capitalize', r'^\$0\.isEmpty\?\$0:\$0\[0\]\.toUpperCase\(\)\+\$0\.substring\(1\)$', r'$0.capitalize()', _s),
  const HelperRule('string.capitalize', r'^\$0\.isEmpty\?\$0:\$0\.substring\(0,1\)\.toUpperCase\(\)\+\$0\.substring\(1\)$', r'$0.capitalize()', _s),
];

final RegExp _header = RegExp(
  r'^[ \t]*(?:static\s+)?(?:[\w<>?,\[\]]+\s+)(\w+)\s*\(([^()]*)\)\s*(=>|\{)',
  multiLine: true,
);

const Set<String> _notFunctions = <String>{'if', 'for', 'while', 'switch', 'catch', 'return', 'else'};

/// Normalises a body expression: strips whitespace, `return`, `;`, `this.`,
/// and renames parameter [params] to `$0..`.
String normalizeBody(String body, List<String> params) {
  String s = body.trim();
  if (s.startsWith('{')) {
    s = s.substring(1, s.lastIndexOf('}')).trim();
  }
  if (s.startsWith('return ') || s.startsWith('return\n')) s = s.substring(6).trim();
  s = s.replaceAll(RegExp(r';\s*$'), '').replaceAll(RegExp(r'\s+'), '').replaceAll('this.', '');
  for (int i = 0; i < params.length; i++) {
    s = s.replaceAllMapped(RegExp(r'(?<![\w.$])' + RegExp.escape(params[i]) + r'(?!\w)'), (Match _) => '\$$i');
  }
  return s;
}

/// Parses param names from a signature list like `String? s, int n`.
List<String> parseParams(String sig) => <String>[
  for (final String p in sig.split(',')) if (p.trim().isNotEmpty) p.trim().split(RegExp(r'\s+')).last.replaceAll('this.', ''),
];

/// Index of the matching `}` for the `{` at [open] (string/comment naive but
/// quote-aware), or -1.
int _matchBrace(String t, int open) {
  int depth = 0;
  String? q;
  for (int i = open; i < t.length; i++) {
    final String c = t[i];
    if (q != null) {
      if (c == r'\') {
        i++;
      } else if (c == q) {
        q = null;
      }
      continue;
    }
    if (c == "'" || c == '"') {
      q = c;
    } else if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// Scans [sources] (path -> text) for redundant helpers. Emits one finding per
/// helper (kind `wow:redundant-helper`) whose fix deletes the function and
/// rewrites single-argument call sites found in [sources].
List<Finding> findRedundantHelpers(Map<String, String> sources, {List<HelperRule>? rules}) {
  final List<HelperRule> rs = rules ?? builtinHelperRules;
  final List<Finding> out = <Finding>[];
  sources.forEach((String file, String text) {
    for (final RegExpMatch m in _header.allMatches(text)) {
      final String name = m.group(1)!;
      if (_notFunctions.contains(name)) continue;
      final List<String> params = parseParams(m.group(2)!);
      final int bodyStart = m.end;
      int end;
      String body;
      if (m.group(3) == '=>') {
        final int semi = text.indexOf(';', bodyStart);
        if (semi < 0) continue;
        body = text.substring(bodyStart, semi);
        end = semi + 1;
      } else {
        final int close = _matchBrace(text, m.end - 1);
        if (close < 0) continue;
        body = text.substring(m.end - 1, close + 1);
        end = close + 1;
      }
      final String norm = normalizeBody(body, params);
      for (final HelperRule r in rs) {
        if (r.paramCount != params.length || !RegExp(r.bodyPattern).hasMatch(norm)) continue;
        final int startOff = text.lastIndexOf('\n', m.start) + 1;
        final ({int line, int col}) a = offsetToLineCol(text, m.start);
        final ({int line, int col}) z = offsetToLineCol(text, end);
        final Map<String, int> range = makeRange(a.line, 1, z.line, z.col);
        final List<Map<String, dynamic>> edits = <Map<String, dynamic>>[
          <String, dynamic>{'file': file, 'range': range, 'newText': ''},
        ];
        final List<Map<String, dynamic>> related = <Map<String, dynamic>>[];
        final RegExp call = RegExp(r'(?<![\w.])' + RegExp.escape(name) + r'\(\s*([\w.]+)\s*\)');
        sources.forEach((String f2, String t2) {
          for (final RegExpMatch c in call.allMatches(t2)) {
            // Skip the declaration itself.
            if (f2 == file && c.start >= startOff && c.end <= end) continue;
            final ({int line, int col}) s = offsetToLineCol(t2, c.start);
            final ({int line, int col}) e = offsetToLineCol(t2, c.end);
            final Map<String, int> cr = makeRange(s.line, s.col, e.line, e.col);
            edits.add(<String, dynamic>{'file': f2, 'range': cr, 'newText': r.replacement.replaceAll(r'$0', c.group(1)!)});
            related.add(<String, dynamic>{'file': f2, 'range': cr});
          }
        });
        // Callers we could not rewrite (complex args, tear-offs) make deletion unsafe.
        final RegExp anyUse = RegExp(r'(?<![\w.])' + RegExp.escape(name) + r'\b');
        int uses = 0;
        sources.forEach((String f2, String t2) {
          for (final RegExpMatch c in anyUse.allMatches(t2)) {
            if (f2 == file && c.start >= startOff && c.end <= end) continue;
            uses++;
          }
        });
        final int unredirected = uses - related.length;
        out.add(<String, dynamic>{
          'kind': 'wow:redundant-helper',
          'ruleId': 'helper.${r.id}',
          'file': file,
          'range': range,
          'severity': 'info',
          'message': 'Local helper `$name` reimplements ${r.id}; delete it and use `${r.replacement}` (${related.length} caller(s)).',
          'snippet': text.substring(m.start, end).trim().split('\n').first,
          'hash': fnv1a64Hex(norm),
          'unredirectedUses': unredirected,
          'fix': <String, dynamic>{'safety': unredirected > 0 ? 'review' : r.safety, 'edits': edits, 'addImports': <String>[r.importUri]},
          'related': related,
          'confidence': 0.85,
        });
        break;
      }
    }
  });
  return out;
}
