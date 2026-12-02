/// `saropa_scan hooks install|uninstall`: git pre-commit hook.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../runner_api.dart';
import '../wow/precommit.dart';
import 'wow_support.dart';

/// Default hook invocation; single source for the option default and the
/// fallback when `args.option` is typed nullable.
const String _defaultHookCommand = 'dart run saropa_scan';

Future<String?> _git(String root, List<String> a) async {
  try {
    final ProcessResult r = await Process.run(
      'git',
      a,
      workingDirectory: root,
      stdoutEncoding: utf8,
    );
    if (r.exitCode != 0) return null;
    final String out = (r.stdout as String).trim();
    return out.isEmpty ? null : out;
  } on ProcessException {
    return null;
  }
}

String _realExisting(String path) {
  String cur = p.normalize(p.absolute(path));
  final List<String> rest = <String>[];
  while (FileSystemEntity.typeSync(cur, followLinks: false) ==
      FileSystemEntityType.notFound) {
    rest.insert(0, p.basename(cur));
    final String parent = p.dirname(cur);
    if (parent == cur) break;
    cur = parent;
  }
  String real;
  try {
    real = (FileSystemEntity.isDirectorySync(cur) ? Directory(cur) : File(cur))
        .resolveSymbolicLinksSync();
  } on FileSystemException {
    real = cur;
  }
  return p.joinAll(<String>[real, ...rest]);
}

/// Null when [hooks] (and [hook]) are safe to write; otherwise why not. Safe
/// means: the hooks directory and hook file are not symlinks and the real
/// location lies inside the repository's git dir, its common dir (worktrees)
/// or the work tree (`core.hooksPath` of a repo-committed `.githooks`).
Future<String?> hooksContainmentProblem(
  String root,
  Directory hooks,
  File hook,
) async {
  if (FileSystemEntity.isLinkSync(hooks.path))
    return 'the hooks directory ${hooks.path} is a symlink';
  if (FileSystemEntity.isLinkSync(hook.path))
    return 'the hook file ${hook.path} is a symlink';
  final List<String> bases = <String>[
    for (final String? d in <String?>[
      await _git(root, <String>['rev-parse', '--absolute-git-dir']),
      await _git(root, <String>[
        'rev-parse',
        '--path-format=absolute',
        '--git-common-dir',
      ]),
      await _git(root, <String>['rev-parse', '--show-toplevel']),
    ])
      if (d != null) _realExisting(d),
  ];
  if (bases.isEmpty) {
    // git unavailable: the walk-up fallback only ever yields <repo>/.git/hooks.
    bases.add(_realExisting(p.join(root, '.git')));
  }
  final String real = _realExisting(hooks.path);
  for (final String b in bases) {
    if (p.isWithin(b, real) || p.equals(b, real)) return null;
  }
  return 'the hooks directory resolves to $real, outside this repository';
}

/// Resolves the directory git reads hooks from for the repository containing
/// [root] (honours `core.hooksPath` and worktrees), or null outside a repo.
Future<Directory?> gitHooksDir(String root) async {
  try {
    final ProcessResult r = await Process.run(
      'git',
      <String>['rev-parse', '--git-path', 'hooks'],
      workingDirectory: root,
      stdoutEncoding: utf8,
    );
    if (r.exitCode == 0) {
      final String out = (r.stdout as String).trim();
      if (out.isNotEmpty)
        return Directory(p.isAbsolute(out) ? out : p.join(root, out));
    }
  } on ProcessException {
    // git is not installed: fall back to walking up for a .git directory.
  }
  String dir = p.normalize(p.absolute(root));
  while (true) {
    if (Directory(p.join(dir, '.git')).existsSync())
      return Directory(p.join(dir, '.git', 'hooks'));
    final String parent = p.dirname(dir);
    if (parent == dir) return null;
    dir = parent;
  }
}

/// `saropa_scan hooks install|uninstall [--force] [--command "..."]`.
class HooksCommand implements SubcommandRunner {
  @override
  String get name => 'hooks';
  @override
  String get description =>
      'hooks install|uninstall: git pre-commit hook that scans only staged Dart files';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addFlag(
        'json',
        negatable: false,
        help: 'Print a JSON result instead of text',
      )
      ..addFlag(
        'force',
        negatable: false,
        help:
            'install: replace a pre-commit hook this tool did not write (the old one is kept as pre-commit.bak)',
      )
      ..addOption(
        'command',
        defaultsTo: _defaultHookCommand,
        help:
            'install: how the hook invokes saropa_scan (e.g. a compiled executable path)',
      );
    addRootOption(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final String sub = args.rest.isEmpty ? '' : args.rest.first;
    if (sub != 'install' && sub != 'uninstall') {
      c.err.writeln(
        'Usage: saropa_scan hooks <install|uninstall> [--force] [--command "dart run saropa_scan"]',
      );
      return 2;
    }
    final String root = rootOf(args, c);
    final Directory? hooks = await gitHooksDir(root);
    if (hooks == null) {
      c.err.writeln('Not a git repository: $root');
      return 2;
    }
    final File hook = File(p.join(hooks.path, 'pre-commit'));
    final String? unsafe = await hooksContainmentProblem(root, hooks, hook);
    if (unsafe != null) {
      c.err.writeln(
        'Refusing to touch git hooks: $unsafe.\n'
        'Install it by hand instead: create <repo>/.git/hooks/pre-commit containing\n'
        '${hookScript(command: args.option('command') ?? _defaultHookCommand)}\n'
        'then run: chmod +x .git/hooks/pre-commit',
      );
      return 2;
    }
    final bool json = args['json'] == true;
    void report(String status, String text) {
      if (json) {
        c.out.writeln(
          prettyJson.convert(<String, dynamic>{
            'version': 1,
            'action': sub,
            'status': status,
            'hook': hook.path,
          }),
        );
      } else {
        c.out.writeln(text);
      }
    }

    if (sub == 'uninstall') {
      final HookResult r = uninstallHookFile(hook);
      if (r == HookResult.uninstalled) {
        final File bak = File('${hook.path}.bak');
        report(
          'uninstalled',
          'Removed ${hook.path}${bak.existsSync() ? '\nYour previous hook is still at ${bak.path}.' : ''}',
        );
        return 0;
      }
      report(
        'notInstalled',
        hook.existsSync()
            ? 'The pre-commit hook at ${hook.path} was not installed by saropa_scan; left untouched.'
            : 'No saropa_scan hook installed.',
      );
      return hook.existsSync() ? 1 : 0;
    }

    final String script =
        hookScript(command: args.option('command') ?? _defaultHookCommand);
    final bool force = args['force'] == true;
    if (hook.existsSync() &&
        force &&
        !hook.readAsStringSync().contains(hookMarker)) {
      hook.copySync('${hook.path}.bak');
    }
    final HookResult r = installHookFile(hook, force: force, script: script);
    switch (r) {
      case HookResult.alreadyForeign:
        c.err.writeln(
          'A pre-commit hook already exists at ${hook.path} and was not written by saropa_scan.\nRe-run with --force to replace it (a copy is kept as pre-commit.bak).',
        );
        return 2;
      case HookResult.installed:
      case HookResult.updated:
        report(
          r.name,
          '${r == HookResult.updated ? 'Updated' : 'Installed'} pre-commit hook at ${hook.path}\nIt scans only the staged .dart files; bypass once with `git commit --no-verify`.',
        );
        return 0;
      case HookResult.noGitDir:
      case HookResult.uninstalled:
      case HookResult.notInstalled:
        return 2;
    }
  }
}
