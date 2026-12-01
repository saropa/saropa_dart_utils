/// `saropa_scan hooks install|uninstall`: git pre-commit hook.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../runner_api.dart';
import '../wow/precommit.dart';
import 'wow_support.dart';

/// Resolves the directory git reads hooks from for the repository containing
/// [root] (honours `core.hooksPath` and worktrees), or null outside a repo.
Future<Directory?> gitHooksDir(String root) async {
  try {
    final ProcessResult r = await Process.run('git', <String>['rev-parse', '--git-path', 'hooks'], workingDirectory: root, stdoutEncoding: utf8);
    if (r.exitCode == 0) {
      final String out = (r.stdout as String).trim();
      if (out.isNotEmpty) return Directory(p.isAbsolute(out) ? out : p.join(root, out));
    }
  } on ProcessException {
    // git is not installed: fall back to walking up for a .git directory.
  }
  String dir = p.normalize(p.absolute(root));
  while (true) {
    if (Directory(p.join(dir, '.git')).existsSync()) return Directory(p.join(dir, '.git', 'hooks'));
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
  String get description => 'hooks install|uninstall: git pre-commit hook that scans only staged Dart files';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addFlag('json', negatable: false, help: 'Print a JSON result instead of text')
      ..addFlag('force', negatable: false, help: 'install: replace a pre-commit hook this tool did not write (the old one is kept as pre-commit.bak)')
      ..addOption('command', defaultsTo: 'dart run saropa_scan', help: 'install: how the hook invokes saropa_scan (e.g. a compiled executable path)');
    addRootOption(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final String sub = args.rest.isEmpty ? '' : args.rest.first;
    if (sub != 'install' && sub != 'uninstall') {
      c.err.writeln('Usage: saropa_scan hooks <install|uninstall> [--force] [--command "dart run saropa_scan"]');
      return 2;
    }
    final String root = rootOf(args, c);
    final Directory? hooks = await gitHooksDir(root);
    if (hooks == null) {
      c.err.writeln('Not a git repository: $root');
      return 2;
    }
    final File hook = File(p.join(hooks.path, 'pre-commit'));
    final bool json = args['json'] == true;
    void report(String status, String text) {
      if (json) {
        c.out.writeln(prettyJson.convert(<String, dynamic>{'version': 1, 'action': sub, 'status': status, 'hook': hook.path}));
      } else {
        c.out.writeln(text);
      }
    }

    if (sub == 'uninstall') {
      final HookResult r = uninstallHookFile(hook);
      if (r == HookResult.uninstalled) {
        final File bak = File('${hook.path}.bak');
        report('uninstalled', 'Removed ${hook.path}${bak.existsSync() ? '\nYour previous hook is still at ${bak.path}.' : ''}');
        return 0;
      }
      report('notInstalled', hook.existsSync() ? 'The pre-commit hook at ${hook.path} was not installed by saropa_scan; left untouched.' : 'No saropa_scan hook installed.');
      return hook.existsSync() ? 1 : 0;
    }

    final String script = hookScript(command: args['command'] as String);
    final bool force = args['force'] == true;
    if (hook.existsSync() && force && !hook.readAsStringSync().contains(hookMarker)) {
      hook.copySync('${hook.path}.bak');
    }
    final HookResult r = installHookFile(hook, force: force, script: script);
    switch (r) {
      case HookResult.alreadyForeign:
        c.err.writeln('A pre-commit hook already exists at ${hook.path} and was not written by saropa_scan.\nRe-run with --force to replace it (a copy is kept as pre-commit.bak).');
        return 2;
      case HookResult.installed:
      case HookResult.updated:
        report(r.name, '${r == HookResult.updated ? 'Updated' : 'Installed'} pre-commit hook at ${hook.path}\nIt scans only the staged .dart files; bypass once with `git commit --no-verify`.');
        return 0;
      case HookResult.noGitDir:
      case HookResult.uninstalled:
      case HookResult.notInstalled:
        return 2;
    }
  }
}
