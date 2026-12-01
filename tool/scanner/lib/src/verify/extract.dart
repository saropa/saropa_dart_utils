/// Member-pruned extraction for util libraries that import Flutter.
///
/// Many util files import a UI package for one unrelated member (e.g. a
/// `DateTimeRange` getter). The pure member under test still runs on the plain
/// VM if the Flutter-dependent MEMBERS are removed. This module builds such a
/// copy of the file and nothing else:
///
/// * the file text is kept byte-for-byte, except that (a) imports/exports
///   whose closure is Flutter-bound are dropped, (b) relative directives become
///   `package:` URIs, and (c) members the compiler rejects (they referenced the
///   dropped Flutter symbols) are blanked out;
/// * members that must stay (the ones under test) are PROTECTED: if the
///   compiler rejects one, extraction fails and the rule stays `unverifiable`.
///
/// So a `verified-extracted` result executes the real implementation text of
/// the member under test and of every helper it needs; it only proves nothing
/// about the removed members.
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;

import 'imports.dart';

/// A removable region of the source.
class _Span {
  _Span(this.owner, this.name, this.start, this.end, {required this.isMember});
  final String owner;
  final String name;
  final int start;
  final int end;
  final bool isMember;
}

/// One compiler error in the extracted file.
class CheckError {
  const CheckError(this.line, this.col, this.message);
  final int line;
  final int col;
  final String message;
}

/// Result of [extractLibrary].
class ExtractedLibrary {
  ExtractedLibrary.ok(String this.source, this.packages, this.removed)
    : failure = null;
  ExtractedLibrary.failed(String this.failure)
    : source = null,
      packages = const <String>{},
      removed = const <String>[];

  /// Pruned source, or null on failure.
  final String? source;
  final Set<String> packages;

  /// `Owner.member` names that were blanked out.
  final List<String> removed;
  final String? failure;
}

/// Names (as `owner.name`) of members that must survive pruning.
typedef Protected = Set<String>;

List<_Span> _spans(String src) {
  final unit = parseString(content: src, throwIfDiagnostics: false).unit;
  final List<_Span> out = <_Span>[];
  for (final CompilationUnitMember d in unit.declarations) {
    String name = '';
    if (d is NamedCompilationUnitMember) {
      name = d.name.lexeme;
    } else if (d is ExtensionDeclaration) {
      name = d.name?.lexeme ?? '';
    } else if (d is TopLevelVariableDeclaration) {
      name = d.variables.variables
          .map((VariableDeclaration v) => v.name.lexeme)
          .join(',');
    }
    out.add(_Span('', name, d.offset, d.end, isMember: false));
    List<ClassMember>? members;
    if (d is ExtensionDeclaration) members = d.members;
    if (d is ClassDeclaration) members = d.members;
    if (d is MixinDeclaration) members = d.members;
    if (d is EnumDeclaration) members = d.members;
    if (members != null) {
      for (final ClassMember m in members) {
        String mn = '';
        if (m is MethodDeclaration) mn = m.name.lexeme;
        if (m is FieldDeclaration)
          mn = m.fields.variables
              .map((VariableDeclaration v) => v.name.lexeme)
              .join(',');
        if (m is ConstructorDeclaration) mn = m.name?.lexeme ?? '';
        out.add(_Span(name, mn, m.offset, m.end, isMember: true));
      }
    }
  }
  return out;
}

String _blank(String src, int start, int end) {
  final StringBuffer b = StringBuffer(src.substring(0, start));
  for (int i = start; i < end; i++) {
    b.write(src[i] == '\n' ? '\n' : ' ');
  }
  b.write(src.substring(end));
  return b.toString();
}

/// Rewrites directives of the util file at [filePath]: drops Flutter-bound
/// imports/exports, makes relative URIs `package:` URIs. Null when the file
/// uses `part`/`part of` (not supported).
/// Directive-rewritten source of a util file plus what it kept.
class PreparedLibrary {
  PreparedLibrary(this.text, this.packages, this.dropped, this.imports);
  final String text;
  final Set<String> packages;
  final List<String> dropped;

  /// Kept import URIs, each `uri` or `uri as prefix`.
  final List<String> imports;
}

/// Directive analysis of [filePath] (no execution); null when it uses `part`.
PreparedLibrary? prepareLibrary(
  String filePath,
  String repoRoot,
  String pkg, {
  String? Function(String pkgUri)? localFor,
}) {
  final String src = File(filePath).readAsStringSync();
  final unit = parseString(content: src, throwIfDiagnostics: false).unit;
  final Set<String> packages = <String>{};
  final List<String> dropped = <String>[];
  final List<String> kept = <String>[];
  final List<String> partTexts = <String>[];
  String out = src;
  final List<({int start, int end, String? replacement})> edits =
      <({int start, int end, String? replacement})>[];
  final String libDir = p.join(repoRoot, 'lib');
  for (final Directive d in unit.directives) {
    if (d is PartOfDirective) return null;
    if (d is PartDirective) {
      final String? uri = d.uri.stringValue;
      if (uri == null || uri.contains(':')) return null;
      final File pf = File(p.normalize(p.join(p.dirname(filePath), uri)));
      if (!pf.existsSync()) return null;
      final String psrc = pf.readAsStringSync();
      final punit = parseString(content: psrc, throwIfDiagnostics: false).unit;
      final PartOfDirective? po = punit.directives
          .whereType<PartOfDirective>()
          .firstOrNull;
      if (po == null) return null;
      // The part's declarations are appended to the library text below.
      partTexts.add(psrc.replaceRange(0, po.end, ''.padRight(po.end)));
      edits.add((start: d.offset, end: d.end, replacement: null));
      continue;
    }
    if (d is! NamespaceDirective) continue;
    final String? uri = d.uri.stringValue;
    if (uri == null) continue;
    String pkgUri = uri;
    if (!uri.contains(':')) {
      final String abs = p.normalize(p.join(p.dirname(filePath), uri));
      if (!p.isWithin(libDir, abs)) {
        edits.add((start: d.offset, end: d.end, replacement: null));
        continue;
      }
      pkgUri =
          'package:$pkg/${p.posix.joinAll(p.split(p.relative(abs, from: libDir)))}';
    }
    if (pkgUri.startsWith('dart:')) {
      if (const <String>{
        'dart:ui',
        'dart:html',
        'dart:js',
        'dart:js_interop',
        'dart:js_util',
      }.contains(pkgUri)) {
        dropped.add(pkgUri);
        edits.add((start: d.offset, end: d.end, replacement: null));
      }
      continue;
    }
    final ImportClosure c = scanClosure(pkgUri, repoRoot, pkg);
    if (c.blockedBy != null) {
      dropped.add(pkgUri);
      final String? local =
          pkgUri.startsWith('package:$pkg/') && localFor != null
          ? localFor(pkgUri)
          : null;
      if (local != null) {
        // Replace by the member-pruned sibling copy of that library.
        final String q = src.substring(d.uri.offset, d.uri.end)[0];
        edits.add((
          start: d.uri.offset,
          end: d.uri.end,
          replacement: '$q$local$q',
        ));
      } else {
        edits.add((start: d.offset, end: d.end, replacement: null));
      }
      continue;
    }
    packages.addAll(c.packages);
    if (d is ImportDirective) {
      final String? pre = d.prefix?.name;
      kept.add(pre == null ? pkgUri : '$pkgUri as $pre');
    }
    if (pkgUri != uri) {
      final String quoted = src.substring(d.uri.offset, d.uri.end);
      final String q = quoted.isNotEmpty ? quoted[0] : "'";
      edits.add((
        start: d.uri.offset,
        end: d.uri.end,
        replacement: '$q$pkgUri$q',
      ));
    }
  }
  edits.sort((a, b) => b.start.compareTo(a.start));
  for (final e in edits) {
    out = e.replacement == null
        ? _blank(out, e.start, e.end)
        : out.replaceRange(e.start, e.end, e.replacement!);
  }
  if (partTexts.isNotEmpty) out = '$out\n${partTexts.join('\n')}';
  return PreparedLibrary(out, packages, dropped, kept);
}

/// Builds the pruned copy of [filePath]. [check] compiles a candidate source
/// (written by the caller to a file of its choosing) and returns the compiler
/// errors located in that source. [protected] lists `Owner.name` members that
/// must survive; [protectedFailures] receives those that did not.
Future<ExtractedLibrary> extractLibrary({
  required String filePath,
  required String repoRoot,
  required String pkg,
  required Protected protected,
  required Future<List<CheckError>> Function(String source) check,
  Map<String, String>? protectedFailures,
  String? Function(String pkgUri)? localFor,
  int maxRounds = 8,
}) async {
  final prep = prepareLibrary(filePath, repoRoot, pkg, localFor: localFor);
  if (prep == null)
    return ExtractedLibrary.failed('library uses part directives');
  String text = prep.text;
  final List<String> removed = <String>[];
  for (int round = 0; round < maxRounds; round++) {
    final List<CheckError> errs = await check(text);
    if (errs.isEmpty) {
      return ExtractedLibrary.ok(text, prep.packages, removed);
    }
    final List<_Span> spans = _spans(text);
    final List<int> lineStarts = <int>[0];
    for (int i = 0; i < text.length; i++) {
      if (text[i] == '\n') lineStarts.add(i + 1);
    }
    bool progressed = false;
    for (final CheckError er in errs) {
      if (er.line < 1 || er.line > lineStarts.length) continue;
      final int off = lineStarts[er.line - 1] + er.col - 1;
      _Span? best;
      for (final _Span s in spans) {
        if (off >= s.start &&
            off < s.end &&
            (best == null || (s.end - s.start) < (best.end - best.start)))
          best = s;
      }
      if (best == null) {
        // Error in a directive/outside any declaration: cannot fix by pruning.
        return ExtractedLibrary.failed(
          'compile error outside any member: ${er.message}',
        );
      }
      final String key = best.isMember
          ? '${best.owner}.${best.name}'
          : best.name;
      if (text.substring(best.start, best.end).trim().isEmpty)
        continue; // already blanked this round
      if (protected.contains(key) ||
          (!best.isMember &&
              protected.any((String x) => x.startsWith('$key.')))) {
        protectedFailures?[key] = er.message;
        if (protectedFailures == null)
          return ExtractedLibrary.failed(
            'member under test does not compile without Flutter: $key (${er.message})',
          );
      }
      text = _blank(text, best.start, best.end);
      removed.add(key);
      progressed = true;
    }
    if (!progressed)
      return ExtractedLibrary.failed('compile errors could not be pruned');
  }
  return ExtractedLibrary.failed('pruning did not converge');
}
