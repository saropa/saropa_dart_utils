/// Replacement comments: `// saropa_scan: <rule> (was: <old>) [<tag>]`.
///
/// [augmentWithProvenanceComments] is a PURE function over Finding JSON maps:
/// it appends one zero-width insertion edit to each finding's `fix.edits`, so
/// the comment is accepted or dropped together with its fix by FixRunner
/// (which applies edits bottom-up and treats identical edits as duplicates).
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/ast/token.dart';

import '../fix/journal.dart' show UnsafePathException, atomicWrite;
import '../fix/text_utils.dart';
import 'hashing.dart';
import 'provenance_config.dart';
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

/// Marker key on comment edits (ignored by FixRunner, used by the manifest).
const String kProvenanceEditKey = 'provenance';

final RegExp _headerRe = RegExp(
  r'^//[ \t]?saropa_scan:[ \t]+(?!ignore)(\S+)(?:[ \t]+\(was:.*\))?[ \t]+\[([0-9a-f]{7})\][ \t]*$',
);
final RegExp _wasRe = RegExp(r'^//[ \t]?saropa_scan-was:.*$');

/// True when [lexeme] (a whole `//` comment) is a provenance comment.
bool isProvenanceComment(String lexeme) =>
    _headerRe.hasMatch(lexeme) || _wasRe.hasMatch(lexeme);

/// Short stable tag for a replacement (content based, not position based).
String provenanceTag(String ruleId, String before, String after) =>
    sha256OfString('$ruleId\u0000${_norm(before)}\u0000${_norm(after)}')
        .substring(0, 7);

String _norm(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

/// Result of [augmentWithProvenanceComments].
class CommentAugmentation {
  CommentAugmentation(this.findings, this.notes, this.commented);

  /// New list (inputs are not mutated); findings without a comment are the
  /// original instances.
  final List<Map<String, dynamic>> findings;

  /// Why a finding got no comment (diagnostics, never errors).
  final List<String> notes;
  final int commented;
}

class _Ctx {
  _Ctx(this.text) {
    unit = parseString(content: text, throwIfDiagnostics: false).unit;
    starts = lineStarts(text);
    _collect();
  }

  final String text;
  late final CompilationUnit unit;
  late final List<int> starts;
  final List<(int, int)> spans = <(int, int)>[]; // multi-line strings/comments
  final List<Token> comments = <Token>[];

  void _collect() {
    final _V v = _V(text, spans);
    unit.accept(v);
    Token? t = unit.beginToken;
    while (t != null) {
      for (Token? c = t.precedingComments; c != null; c = c.next) {
        comments.add(c);
        if (c.lexeme.contains('\n')) spans.add((c.offset, c.end));
      }
      if (t.type == TokenType.EOF) break;
      t = t.next;
    }
  }

  int lineOf(int off) {
    int lo = 0, hi = starts.length - 1;
    while (lo < hi) {
      final int mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= off) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo; // 0-based
  }

  int lineEnd(int line) {
    int e = line + 1 < starts.length ? starts[line + 1] : text.length;
    while (e > starts[line] &&
        (text.codeUnitAt(e - 1) == 0x0A || text.codeUnitAt(e - 1) == 0x0D)) {
      e--;
    }
    return e;
  }

  String indentOf(int line) {
    int i = starts[line];
    final int end = lineEnd(line);
    while (i < end && (text[i] == ' ' || text[i] == '\t')) {
      i++;
    }
    return text.substring(starts[line], i);
  }

  bool insideSpan(int off) =>
      spans.any(((int, int) s) => s.$1 < off && off < s.$2);

  /// Moves a line-start offset out of any multi-line string / block comment.
  int climb(int off) {
    int o = off;
    for (int guard = 0; guard < 100; guard++) {
      (int, int)? hit;
      for (final (int, int) s in spans) {
        if (s.$1 < o && o < s.$2) {
          hit = s;
          break;
        }
      }
      if (hit == null) return o;
      o = starts[lineOf(hit.$1)];
    }
    return o;
  }
}

class _V extends GeneralizingAstVisitor<void> {
  _V(this.text, this.spans);
  final String text;
  final List<(int, int)> spans;

  @override
  void visitSingleStringLiteral(SingleStringLiteral node) {
    if (text.substring(node.offset, node.end).contains('\n')) {
      spans.add((node.offset, node.end));
    }
    super.visitSingleStringLiteral(node);
  }
}

Statement? _innermostStatement(CompilationUnit u, int off) {
  Statement? best;
  final _S s = _S(off, (Statement st) => best = st);
  u.accept(s);
  return best;
}

class _S extends GeneralizingAstVisitor<void> {
  _S(this.off, this.set);
  final int off;
  final void Function(Statement) set;

  @override
  void visitStatement(Statement node) {
    if (node is! Block && node.offset <= off && off < node.end) set(node);
    super.visitStatement(node);
  }
}

class _Site {
  _Site(this.offset, this.eol, this.indent);
  int offset;
  bool eol;
  String indent;
}

class _Plan {
  _Plan(
    this.findingIndex,
    this.file,
    this.tag,
    this.rule,
    this.lines,
    this.site,
  );
  final int findingIndex;
  final String file;
  final String tag;
  final String rule;
  final List<String> lines;
  _Site site;
}

/// Pure transform: adds comment edits. [readSource] returns the decoded text
/// of a root-relative file (null = unreadable: no comment).
CommentAugmentation augmentWithProvenanceComments(
  List<Map<String, dynamic>> findings, {
  required String? Function(String file) readSource,
  CommentMode mode = CommentMode.brief,
  CommentPlacement placement = CommentPlacement.above,
}) {
  if (mode == CommentMode.off)
    return CommentAugmentation(findings, <String>[], 0);
  final List<String> notes = <String>[];
  final Map<String, _Ctx?> ctxs = <String, _Ctx?>{};
  final Map<String, List<(int, int)>> editSpans = <String, List<(int, int)>>{};
  final List<_Plan> plans = <_Plan>[];

  _Ctx? ctx(String f) => ctxs.putIfAbsent(f, () {
    final String? t = readSource(f);
    return t == null ? null : _Ctx(t);
  });

  // Pass 0: edit spans per file (to avoid inserting inside another edit).
  final Map<int, List<(String, int, int, String, String?)>> resolved =
      <int, List<(String, int, int, String, String?)>>{};
  for (int i = 0; i < findings.length; i++) {
    final Object? fix = findings[i]['fix'];
    if (fix is! Map) continue;
    final Object? es = fix['edits'];
    if (es is! List) continue;
    final String ff = (findings[i]['file'] as String?) ?? '';
    for (final Object? e in es) {
      if (e is! Map || e[kProvenanceEditKey] != null) continue;
      final String file = (jsonOpt<String>(e, 'file')) ?? ff;
      final Object? r = e['range'];
      final _Ctx? c = ctx(file);
      if (c == null || r is! Map) continue;
      final int? s = toOffset(
        c.text,
        c.starts,
        jsonReq<int>(r, 'startLine'),
        jsonReq<int>(r, 'startCol'),
      );
      final int? en = toOffset(
        c.text,
        c.starts,
        jsonReq<int>(r, 'endLine'),
        jsonReq<int>(r, 'endCol'),
      );
      if (s == null || en == null || en < s) continue;
      (resolved[i] ??= <(String, int, int, String, String?)>[]).add((
        file,
        s,
        en,
        '${e['newText']}',
        jsonOpt<String>(e, 'oldText'),
      ));
      (editSpans[file] ??= <(int, int)>[]).add((s, en));
    }
  }

  for (int i = 0; i < findings.length; i++) {
    final List<(String, int, int, String, String?)>? es = resolved[i];
    if (es == null || es.isEmpty) continue;
    final String file = es.first.$1;
    final _Ctx c = ctx(file)!;
    final String rule = '${findings[i]['ruleId'] ?? ''}'.trim();
    if (rule.isEmpty || RegExp(r'\s').hasMatch(rule)) {
      notes.add('finding #$i: no usable ruleId, no comment');
      continue;
    }
    final List<(String, int, int, String, String?)> mine = es
        .where(((String, int, int, String, String?) e) => e.$1 == file)
        .toList();
    final String eol = detectEol(c.text);
    bool allNoop = true;
    final List<String> befores = <String>[], afters = <String>[];
    for (final (String, int, int, String, String?) e in mine) {
      final String cur = c.text.substring(e.$2, e.$3);
      final String nt = normalizeEol(e.$4, eol);
      if (cur != nt) allNoop = false;
      befores.add(cur);
      afters.add(e.$4);
    }
    if (allNoop) continue; // already applied: stay idempotent
    final String before = befores.join(' | ');
    final String after = afters.join(' | ');
    final String tag = provenanceTag(rule, before, after);

    final int start = mine
        .map(((String, int, int, String, String?) e) => e.$2)
        .reduce((int a, int b) => a < b ? a : b);
    final int end = mine
        .map(((String, int, int, String, String?) e) => e.$3)
        .reduce((int a, int b) => a > b ? a : b);

    final _Site? site = _chooseSite(
      c,
      start,
      end,
      placement == CommentPlacement.eol && mode == CommentMode.brief,
    );
    if (site == null) {
      notes.add('finding #$i ($rule): no safe comment site');
      continue;
    }
    // Never insert strictly inside another edit's span.
    final bool inside = (editSpans[file] ?? const <(int, int)>[]).any(
      ((int, int) s) => s.$1 < site.offset && site.offset < s.$2,
    );
    if (inside) {
      notes.add('finding #$i ($rule): comment site lies inside another edit');
      continue;
    }
    if (_alreadyCommented(c, site, tag)) {
      notes.add('finding #$i ($rule): comment [$tag] already present');
      continue;
    }
    plans.add(
      _Plan(i, file, tag, rule, _commentLines(rule, tag, befores, mode), site),
    );
  }

  // eol sites shared by several findings cannot hold several comments.
  final Map<String, int> eolCount = <String, int>{};
  String key(_Plan p) => '${p.file}\u0000${p.site.offset}\u0000${p.site.eol}';
  for (final _Plan p in plans) {
    if (p.site.eol) eolCount[key(p)] = (eolCount[key(p)] ?? 0) + 1;
  }
  for (final _Plan p in plans) {
    if (p.site.eol && eolCount[key(p)]! > 1) {
      final _Ctx c = ctx(p.file)!;
      final es = resolved[p.findingIndex]!;
      final int st = es
          .map((e) => e.$2)
          .reduce((int a, int b) => a < b ? a : b);
      final int en = es
          .map((e) => e.$3)
          .reduce((int a, int b) => a > b ? a : b);
      p.site = _chooseSite(c, st, en, false) ?? p.site;
    }
  }

  // Group by insertion point: every member carries the identical combined text.
  final Map<String, List<_Plan>> groups = <String, List<_Plan>>{};
  for (final _Plan p in plans) {
    (groups[key(p)] ??= <_Plan>[]).add(p);
  }
  final List<Map<String, dynamic>> out = List<Map<String, dynamic>>.of(
    findings,
  );
  int commented = 0;
  for (final List<_Plan> g in groups.values) {
    final List<_Plan> sorted = List<_Plan>.of(g)
      ..sort((_Plan a, _Plan b) => a.tag.compareTo(b.tag));
    final Set<String> seen = <String>{};
    final List<String> lines = <String>[
      for (final _Plan p in sorted)
        if (seen.add(p.tag)) ...p.lines,
    ];
    final _Plan first = sorted.first;
    final _Ctx c = ctx(first.file)!;
    final String text = first.site.eol
        ? '  ${lines.first}'
        : lines.map((String l) => '${first.site.indent}$l\n').join();
    final (int line, int col) lc = _lineCol(c, first.site.offset);
    for (final _Plan p in g) {
      final Map<String, dynamic> f = Map<String, dynamic>.of(
        out[p.findingIndex],
      );
      final Map<String, dynamic> fix = Map<String, dynamic>.of(
        jsonReq<Map<String, dynamic>>(f, 'fix'),
      );
      final List<dynamic> edits =
          List<dynamic>.of(jsonReq<List<dynamic>>(fix, 'edits'))
            ..add(<String, dynamic>{
              'file': p.file,
              'range': <String, dynamic>{
                'startLine': lc.$1,
                'startCol': lc.$2,
                'endLine': lc.$1,
                'endCol': lc.$2,
              },
              'newText': text,
              'oldText': '',
              kProvenanceEditKey: 'comment',
              'tag': p.tag,
            });
      fix['edits'] = edits;
      f['fix'] = fix;
      out[p.findingIndex] = f;
      commented++;
    }
  }
  return CommentAugmentation(out, notes, commented);
}

(int, int) _lineCol(_Ctx c, int off) {
  final int l = c.lineOf(off);
  return (l + 1, off - c.starts[l] + 1);
}

List<String> _commentLines(
  String rule,
  String tag,
  List<String> befores,
  CommentMode mode,
) {
  if (mode == CommentMode.full) {
    final List<String> out = <String>['// saropa_scan: $rule [$tag]'];
    int n = 0;
    for (final String b in befores) {
      for (final String line in b.split(RegExp(r'\r\n|\r|\n'))) {
        if (n++ >= 30) {
          out.add('// saropa_scan-was: ...');
          return out;
        }
        out.add('// saropa_scan-was: ${_cap(line.trimRight(), 200)}');
      }
    }
    return out;
  }
  final String was = _cap(_norm(befores.join(' | ')), 60);
  return <String>[
    '// saropa_scan: $rule${was.isEmpty ? '' : ' (was: $was)'} [$tag]',
  ];
}

String _cap(String s, int n) => s.length <= n ? s : '${s.substring(0, n - 1)}…';

_Site? _chooseSite(_Ctx c, int start, int end, bool wantEol) {
  if (wantEol) {
    final int l1 = c.lineOf(start), l2 = c.lineOf(end > start ? end - 1 : end);
    if (l1 == l2) {
      final int off = c.lineEnd(l2);
      final bool lineHasComment = c.comments.any((Token t) {
        final int tl = c.lineOf(t.offset);
        return tl <= l2 && c.lineOf(t.end > t.offset ? t.end - 1 : t.end) >= l2;
      });
      if (!lineHasComment && !c.insideSpan(off) && off > c.starts[l2]) {
        // do not append after a line that ends in the middle of a string
        return _Site(off, true, '');
      }
    }
  }
  final Statement? st = _innermostStatement(c.unit, start);
  final int anchor = st != null ? st.offset : start;
  int off = c.climb(c.starts[c.lineOf(anchor)]);
  // a statement can begin before a line that is inside the string: climb again
  off = c.climb(off);
  if (off > start) return null;
  return _Site(off, false, c.indentOf(c.lineOf(off)));
}

bool _alreadyCommented(_Ctx c, _Site s, String tag) {
  final int line = c.lineOf(s.offset);
  final int from = line - 3 < 0 ? 0 : line - 3;
  for (int l = from; l <= line; l++) {
    final String t = c.text.substring(c.starts[l], c.lineEnd(l));
    if (t.contains('saropa_scan:') && t.contains('[$tag]')) return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// Recognition: mask and strip.
// ---------------------------------------------------------------------------

/// Real comment tokens of [text] that are provenance comments: (offset, end).
List<(int, int)> provenanceCommentSpans(String text) {
  if (!text.contains('saropa_scan')) return const <(int, int)>[];
  final CompilationUnit u = parseString(
    content: text,
    throwIfDiagnostics: false,
  ).unit;
  final List<(int, int)> out = <(int, int)>[];
  Token? t = u.beginToken;
  while (t != null) {
    for (Token? c = t.precedingComments; c != null; c = c.next) {
      if (isProvenanceComment(c.lexeme)) out.add((c.offset, c.end));
    }
    if (t.type == TokenType.EOF) break;
    t = t.next;
  }
  return out;
}

/// [text] with every provenance comment blanked to spaces (same length, line
/// breaks kept), so offsets/ranges stay valid. Run regex/token matchers on this
/// output so the original code quoted in `(was: ...)` is never re-flagged.
/// Returns [text] itself (identical) when there is nothing to mask.
String maskProvenanceComments(String text) {
  final List<(int, int)> spans = provenanceCommentSpans(text);
  if (spans.isEmpty) return text;
  final StringBuffer b = StringBuffer();
  int pos = 0;
  for (final (int, int) s in spans) {
    b.write(text.substring(pos, s.$1));
    b.write(' ' * (s.$2 - s.$1));
    pos = s.$2;
  }
  b.write(text.substring(pos));
  return b.toString();
}

/// Removes provenance comments: whole line when the comment stands alone,
/// otherwise the comment plus the whitespace before it.
String stripProvenanceComments(String text) {
  final List<(int, int)> spans = provenanceCommentSpans(text);
  if (spans.isEmpty) return text;
  final StringBuffer b = StringBuffer();
  int pos = 0;
  for (final (int, int) s in spans) {
    int a = s.$1;
    int e = s.$2;
    int ls = a;
    while (ls > pos && text[ls - 1] != '\n' && text[ls - 1] != '\r') {
      ls--;
    }
    final bool alone = text.substring(ls, a).trim().isEmpty && ls >= pos;
    if (alone) {
      a = ls;
      if (e < text.length && text[e] == '\r') e++;
      if (e < text.length && text[e] == '\n') e++;
    } else {
      while (a > pos && (text[a - 1] == ' ' || text[a - 1] == '\t')) {
        a--;
      }
    }
    if (a < pos) a = pos;
    b.write(text.substring(pos, a));
    pos = e;
  }
  b.write(text.substring(pos));
  return b.toString();
}

/// Result of a strip over a directory tree.
class StripReport {
  StripReport(this.changed, this.removedComments);
  final List<String> changed;
  final int removedComments;
}

/// `saropa_scan comments strip`: strips every `.dart` file under [root]
/// (hidden dirs, `.dart_tool`, `build` skipped). Byte-faithful (BOM/EOL kept).
StripReport stripCommentsInTree(String root, {bool dryRun = false}) {
  final List<String> changed = <String>[];
  int removed = 0;
  final Directory d = Directory(root);
  for (final FileSystemEntity e in d.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final String rel = e.path.substring(d.path.length);
    if (RegExp(r'[\\/](\.[^\\/]+|build)[\\/]').hasMatch(rel)) continue;
    final SourceFile? sf = SourceFile.decode(e.readAsBytesSync());
    if (sf == null || !sf.text.contains('saropa_scan')) continue;
    final int n = provenanceCommentSpans(sf.text).length;
    if (n == 0) continue;
    final String out = stripProvenanceComments(sf.text);
    if (out == sf.text) continue;
    removed += n;
    changed.add(rel.replaceAll(r'\', '/').replaceFirst(RegExp(r'^/'), ''));
    if (!dryRun) {
      // Symlink-safe: refuses links in the path or leaving the root, never
      // follows a pre-planted temp file.
      try {
        atomicWrite(e.path, sf.encode(out), root: root);
      } on UnsafePathException {
        changed.removeLast();
        removed -= n;
      }
    }
  }
  changed.sort();
  return StripReport(changed, removed);
}
