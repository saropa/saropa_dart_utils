/// File discovery: pruned directory walk honouring excludes and .gitignore.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'config.dart';

/// Compiled set of exclude globs (same semantics as [matchesAny]).
class GlobSet {
  GlobSet(Iterable<String> globs) {
    for (final g0 in globs) {
      var g = g0.trim().replaceAll('\\', '/');
      if (g.startsWith('./')) g = g.substring(2);
      if (g.isEmpty) continue;
      _res.add(globToRegExp(g));
      if (!g.contains('*') && !g.contains('?')) {
        _prefixes.add(g.endsWith('/') ? g : '$g/');
      }
      // `dir/**` also prunes `dir` itself during the walk.
      if (g.endsWith('/**'))
        _dirRes.add(globToRegExp(g.substring(0, g.length - 3)));
    }
  }

  final List<RegExp> _res = <RegExp>[];
  final List<RegExp> _dirRes = <RegExp>[];
  final List<String> _prefixes = <String>[];

  bool matches(String rel) {
    for (final r in _res) {
      if (r.hasMatch(rel)) return true;
    }
    for (final pf in _prefixes) {
      if (rel.startsWith(pf)) return true;
    }
    return false;
  }

  /// True when the whole directory [rel] can be skipped.
  bool matchesDir(String rel) {
    if (matches(rel)) return true;
    for (final r in _dirRes) {
      if (r.hasMatch(rel)) return true;
    }
    return false;
  }
}

class _GitRule {
  _GitRule(this.re, this.negate, this.dirOnly);
  final RegExp re;
  final bool negate;
  final bool dirOnly;
}

/// Rules of one `.gitignore` file, relative to [base] (a `/`-path relative to the root, '' for root).
class GitignoreFile {
  GitignoreFile._(this.base, this._rules);

  /// Parses [text]; [base] is the directory the file lives in.
  factory GitignoreFile.parse(String text, {String base = ''}) {
    final rules = <_GitRule>[];
    // A UTF-8 BOM (Windows editors) would otherwise glue itself to the first pattern.
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    for (var line in text.split('\n')) {
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
      // Trailing spaces are ignored unless escaped.
      while (line.endsWith(' ') && !line.endsWith('\\ ')) {
        line = line.substring(0, line.length - 1);
      }
      if (line.isEmpty || line.startsWith('#')) continue;
      var negate = false;
      if (line.startsWith('!')) {
        negate = true;
        line = line.substring(1);
      } else if (line.startsWith('\\!') || line.startsWith('\\#')) {
        line = line.substring(1);
      }
      var dirOnly = false;
      if (line.endsWith('/')) {
        dirOnly = true;
        line = line.substring(0, line.length - 1);
      }
      if (line.isEmpty) continue;
      final anchored = line.startsWith('/') || line.contains('/');
      if (line.startsWith('/')) line = line.substring(1);
      final glob = anchored ? line : '**/$line';
      rules.add(_GitRule(globToRegExp(glob), negate, dirOnly));
    }
    return GitignoreFile._(base, rules);
  }

  final String base;
  final List<_GitRule> _rules;

  bool get isEmpty => _rules.isEmpty;

  /// null = no rule matched; true = ignored; false = re-included.
  bool? verdict(String rel, bool isDir) {
    String sub;
    if (base.isEmpty) {
      sub = rel;
    } else if (rel.startsWith('$base/')) {
      sub = rel.substring(base.length + 1);
    } else {
      return null;
    }
    bool? v;
    for (final r in _rules) {
      if (r.dirOnly && !isDir) continue;
      if (r.re.hasMatch(sub)) v = !r.negate;
    }
    return v;
  }
}

GitignoreFile? _loadGitignore(String dirAbs, String base) {
  final f = File(p.join(dirAbs, '.gitignore'));
  if (!f.existsSync()) return null;
  try {
    final g = GitignoreFile.parse(f.readAsStringSync(), base: base);
    return g.isEmpty ? null : g;
  } on FileSystemException {
    return null;
  }
}

bool _ignored(List<GitignoreFile> stack, String rel, bool isDir) {
  var res = false;
  for (final g in stack) {
    final v = g.verdict(rel, isDir);
    if (v != null) res = v;
  }
  return res;
}

/// Root-relative `/` path of [abs]. [context] is injectable so Windows/POSIX
/// behaviour can be simulated. A path on another drive/share (no relative form
/// exists) yields `../<...>` so callers' `startsWith('..')` guard rejects it.
String relPosix(String root, String abs, {p.Context? context}) {
  final c = context ?? p.context;
  final rel = c.relative(abs, from: root);
  if (c.isAbsolute(rel)) {
    final prefix = c.rootPrefix(rel);
    final tail =
        c.split(rel.substring(prefix.length)).where((s) => s.isNotEmpty);
    return p.posix.joinAll(<String>[
      '..',
      prefix.replaceAll(RegExp(r'[\\/:]+'), '_'),
      ...tail,
    ]);
  }
  return p.posix.joinAll(c.split(rel));
}

/// A linked worktree pointer: the gitdir path ENDS in `/worktrees/<name>`.
/// Anchoring to the end plus a `/modules/` negative lookahead rejects submodules nested inside a worktree
/// (`.../worktrees/wt/modules/sub`) and submodules named `worktrees/foo`
/// (`.../modules/worktrees/foo`).
final RegExp _linkedGitdir = RegExp(
  r'^gitdir:(?![^\n]*/modules/)[^\n]*/worktrees/[^/\n]+/?[ \t\r]*$',
  multiLine: true,
);

/// True when [dirAbs] is the root of a linked git worktree.
///
/// A linked worktree has a `.git` FILE (not a directory) whose content is
/// `gitdir: <repo>/.git/worktrees/<name>`. Submodules also use a `.git` file
/// but point into `.git/modules/`, so the `worktrees` segment is required to
/// avoid excluding submodules. Unreadable files count as "not a worktree" so
/// a permission error never hides code from the scan.
bool isLinkedWorktree(String dirAbs) {
  final f = File(p.join(dirAbs, '.git'));
  // A `.git` directory is a full clone (or the main worktree): never a linked
  // one. Links are followed so a symlinked `.git` file is still recognised.
  if (FileSystemEntity.typeSync(f.path) != FileSystemEntityType.file) {
    return false;
  }
  try {
    // Backslashes (Windows gitdir paths) are normalised before matching.
    final text = f.readAsStringSync().replaceAll('\\', '/');
    return _linkedGitdir.hasMatch(text);
  } on FileSystemException {
    return false;
  }
}

/// Walks [starts] (absolute files or directories under [root]) and returns
/// the sorted, de-duplicated relative paths of `.dart` files that pass the
/// exclude globs and (optionally) .gitignore. Missing starts are reported in [errors].
///
/// With [excludeWorktrees], nested linked git worktrees are pruned (see
/// [isLinkedWorktree]); the root and any explicit start are never pruned.
List<String> walkDartFiles({
  required String root,
  required List<String> starts,
  required GlobSet excludes,
  bool useGitignore = true,
  bool excludeWorktrees = false,
  bool Function(String rel)? skipFile,
  List<String>? errors,
}) {
  final rootN = p.normalize(p.absolute(root));
  final found = <String>{};

  List<GitignoreFile> stackFor(String dirAbs) {
    final stack = <GitignoreFile>[];
    if (!useGitignore) return stack;
    final info = File(p.join(rootN, '.git', 'info', 'exclude'));
    if (info.existsSync()) {
      try {
        final g = GitignoreFile.parse(info.readAsStringSync());
        if (!g.isEmpty) stack.add(g);
      } on FileSystemException {
        // ignore
      }
    }
    // Root .gitignore and every directory down to dirAbs.
    final rel = relPosix(rootN, dirAbs);
    final parts = rel == '.' || rel.isEmpty ? <String>[] : rel.split('/');
    var cur = rootN;
    var base = '';
    final root0 = _loadGitignore(cur, base);
    if (root0 != null) stack.add(root0);
    for (final part in parts) {
      cur = p.join(cur, part);
      base = base.isEmpty ? part : '$base/$part';
      final g = _loadGitignore(cur, base);
      if (g != null) stack.add(g);
    }
    return stack;
  }

  void walkDir(String dirAbs, List<GitignoreFile> stack) {
    List<FileSystemEntity> entries;
    try {
      entries = Directory(dirAbs).listSync(followLinks: false);
    } on FileSystemException catch (e) {
      errors?.add('$dirAbs: ${e.message}');
      return;
    }
    for (final e in entries) {
      final name = p.basename(e.path);
      if (e is Directory) {
        if (name == '.git') continue;
        final rel = relPosix(rootN, e.path);
        if (excludes.matchesDir(rel)) continue;
        // Opt-in: a nested worktree duplicates the tree being scanned, so its
        // findings would be reported twice. Only child dirs are tested here,
        // so the scan root itself is never excluded.
        if (excludeWorktrees && isLinkedWorktree(e.path)) continue;
        if (useGitignore && _ignored(stack, rel, true)) continue;
        final g = useGitignore ? _loadGitignore(e.path, rel) : null;
        walkDir(e.path, g == null ? stack : <GitignoreFile>[...stack, g]);
      } else if ((e is File ||
              (e is Link && FileSystemEntity.isFileSync(e.path))) &&
          name.endsWith('.dart')) {
        final rel = relPosix(rootN, e.path);
        if (rel.startsWith('..')) continue;
        if (excludes.matches(rel)) continue;
        if (skipFile != null && skipFile(rel)) continue;
        if (useGitignore && _ignored(stack, rel, false)) continue;
        found.add(rel);
      }
    }
  }

  for (final s in starts) {
    final abs = p.normalize(p.isAbsolute(s) ? s : p.join(rootN, s));
    final type = FileSystemEntity.typeSync(abs);
    if (type == FileSystemEntityType.file) {
      final rel = relPosix(rootN, abs);
      if (rel.startsWith('..') || !rel.endsWith('.dart')) continue;
      if (excludes.matches(rel)) continue;
      if (skipFile != null && skipFile(rel)) continue;
      final stack = stackFor(p.dirname(abs));
      if (useGitignore && _ignored(stack, rel, false)) continue;
      found.add(rel);
    } else if (type == FileSystemEntityType.directory) {
      final rel = relPosix(rootN, abs);
      if (rel != '.' && rel.isNotEmpty) {
        if (rel.startsWith('..')) continue;
        if (excludes.matchesDir(rel)) continue;
      }
      walkDir(abs, stackFor(abs));
    } else {
      errors?.add('Path not found: $s');
    }
  }
  return found.toList()..sort();
}

/// Parses an `--exclude-from` file: one glob per line, `#` comments and blanks ignored.
List<String> readExcludeFile(String path) {
  final f = File(path);
  if (!f.existsSync())
    throw FormatException('--exclude-from file not found: $path');
  return f
      .readAsLinesSync()
      .map((l) => l.replaceFirst('\uFEFF', '').trim())
      .where((l) => l.isNotEmpty && !l.startsWith('#'))
      .toList();
}
