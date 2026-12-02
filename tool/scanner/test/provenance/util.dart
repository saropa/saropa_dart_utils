import 'dart:convert';
import 'dart:io';

import 'package:saropa_scan/src/provenance/provenance.dart';

/// A finding that replaces the first occurrence of [needle] in [text].
Map<String, dynamic> finding(
  String file,
  String text,
  String needle,
  String newText, {
  String rule = 'string.orEmpty',
  String safety = 'safe',
  int from = 0,
  Map<String, dynamic> extra = const <String, dynamic>{},
}) {
  final int off = text.indexOf(needle, from);
  if (off < 0) throw StateError('needle not found: $needle');
  (int, int) lc(int o) {
    int line = 1, col = 1;
    for (int i = 0; i < o; i++) {
      if (text.codeUnitAt(i) == 10) {
        line++;
        col = 1;
      } else {
        col++;
      }
    }
    return (line, col);
  }

  final (int, int) a = lc(off), b = lc(off + needle.length);
  final Map<String, dynamic> range = <String, dynamic>{
    'startLine': a.$1,
    'startCol': a.$2,
    'endLine': b.$1,
    'endCol': b.$2,
  };
  return <String, dynamic>{
    'kind': 'replaceable',
    'ruleId': rule,
    'file': file,
    'range': range,
    'snippet': needle,
    'fix': <String, dynamic>{
      'safety': safety,
      'edits': <dynamic>[
        <String, dynamic>{'file': file, 'range': range, 'newText': newText},
      ],
    },
    ...extra,
  };
}

const ToolContext kTool = ToolContext(
  toolVersion: '0.1.0',
  catalogHash: 'sha256:cafe',
);

/// Runs git in [dir]; throws on failure. Returns stdout.
String git(String dir, List<String> args, {String? stdin}) {
  final ProcessResult r = Process.runSync(
    'git',
    args,
    workingDirectory: dir,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
    environment: <String, String>{'GIT_TERMINAL_PROMPT': '0'},
  );
  if (r.exitCode != 0) {
    throw StateError('git ${args.join(' ')} failed: ${r.stderr}${r.stdout}');
  }
  return r.stdout as String;
}

/// A fresh repo with one commit containing [files].
Directory makeRepo(
  Map<String, String> files, {
  bool commit = true,
  String name = 'repo',
}) {
  final Directory d = Directory.systemTemp.createTempSync('prov_$name');
  git(d.path, <String>['init', '-q', '-b', 'main']);
  git(d.path, <String>['config', 'user.name', 'T']);
  git(d.path, <String>['config', 'user.email', 't@example.com']);
  git(d.path, <String>['config', 'commit.gpgsign', 'false']);
  git(d.path, <String>['config', 'gpg.format', 'openpgp']);
  files.forEach((String p, String c) {
    File('${d.path}/$p')
      ..createSync(recursive: true)
      ..writeAsStringSync(c);
  });
  if (commit) {
    git(d.path, <String>['add', '-A']);
    git(d.path, <String>['commit', '-q', '-m', 'init']);
  }
  return d;
}

const String kSrc = '''
String f(String? x) {
  final a = x ?? '';
  return a;
}

String g(String? y) {
  return y ?? '';
}
''';

/// Findings for every occurrence of [needle] in lib/**.dart under [root].
List<Map<String, dynamic>> scanDir(
  Directory root,
  String rule,
  String needle,
  String newText, {
  String safety = 'safe',
  String dir = 'lib',
}) {
  final List<Map<String, dynamic>> out = <Map<String, dynamic>>[];
  final Directory d = Directory('${root.path}/$dir');
  if (!d.existsSync()) return out;
  final List<File> files = d
      .listSync(recursive: true)
      .whereType<File>()
      .where((File f) => f.path.endsWith('.dart'))
      .toList()
    ..sort((File a, File b) => a.path.compareTo(b.path));
  for (final File f in files) {
    final String text = f.readAsStringSync();
    final String rel =
        f.path.substring(root.path.length + 1).replaceAll(r'\', '/');
    int from = 0;
    while (true) {
      final int i = text.indexOf(needle, from);
      if (i < 0) break;
      out.add(
        finding(
          rel,
          text,
          needle,
          newText,
          rule: rule,
          safety: safety,
          from: from,
        ),
      );
      from = i + needle.length;
    }
  }
  return out;
}

ProvenanceConfig gitCfg({
  CommitPer per = CommitPer.run,
  bool branch = false,
  bool allowDirty = false,
  SignMode sign = SignMode.auto,
  CommentMode comment = CommentMode.brief,
  bool notes = true,
  List<String> coAuthors = const <String>[],
}) =>
    ProvenanceConfig(
      comment: comment,
      git: GitOptions(
        enabled: true,
        branch: branch,
        commitPer: per,
        allowDirty: allowDirty,
        sign: sign,
        notes: notes,
        coAuthors: coAuthors,
      ),
    );

void write(Directory d, String rel, String content) => File('${d.path}/$rel')
  ..createSync(recursive: true)
  ..writeAsStringSync(content);
