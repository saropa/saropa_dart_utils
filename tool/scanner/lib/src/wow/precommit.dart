// Feature 3: pre-commit hook installer scanning only staged Dart files.
// CLI: saropa_scan hook install|uninstall [--force]
import 'dart:convert';
import 'dart:io';

/// Marker so we only ever overwrite/remove hooks we wrote.
const String hookMarker = '# saropa_scan pre-commit hook';

/// Hook script body (POSIX sh). Scans only the staged Dart files (working-tree
/// content of files that are staged) and blocks the commit when the scan exits
/// non-zero. Uses `scan --files-from <list>` when the installed scanner
/// supports it, else scans the staged files one by one.
String hookScript({String command = 'dart run saropa_scan'}) {
  if (RegExp(r'[\n\r\u0000]').hasMatch(command))
    throw ArgumentError.value(command, 'command', 'must be a single line');
  final String quoted = command.replaceAll("'", "'\\''");
  return '''#!/bin/sh
$hookMarker
SAROPA_SCAN='$quoted'
# A command that is one existing file (e.g. C:\\Program Files\\dart.exe) is run quoted;
# anything else (e.g. dart run saropa_scan) is word-split as before.
run_scan() {
  if [ -f "\$SAROPA_SCAN" ]; then "\$SAROPA_SCAN" "\$@"; else \$SAROPA_SCAN "\$@"; fi
}
list=\$(mktemp) || exit 0
trap 'rm -f "\$list"' EXIT
git diff --cached --name-only -z --diff-filter=ACM | tr '\\000' '\\n' | grep '\\.dart\$' > "\$list"
[ -s "\$list" ] || exit 0
status=0
if run_scan scan --help 2>/dev/null | grep -q -- '--files-from'; then
  run_scan scan --files-from "\$list" || status=\$?
else
  while IFS= read -r f; do
    run_scan scan "\$f" || { s=\$?; [ \$s -gt \$status ] && status=\$s; }
  done < "\$list"
fi
if [ \$status -eq 1 ]; then
  echo "saropa_scan: replaceable code found in staged files. Fix it, or commit with --no-verify." >&2
fi
exit \$status
''';
}

/// Parses `git diff --cached --name-only -z` output into .dart paths.
List<String> parseStagedDart(String nulSeparated) => <String>[
      for (final String p in nulSeparated.split('\u0000'))
        if (p.endsWith('.dart')) p,
    ];

/// Returns staged Dart files by running git (injectable [runGit] for tests).
Future<List<String>> stagedDartFiles(
  String repoRoot, {
  Future<String> Function(List<String> args, String cwd)? runGit,
}) async {
  Future<String> defaultRun(List<String> a, String cwd) async {
    final ProcessResult r = await Process.run(
      'git',
      a,
      workingDirectory: cwd,
      stdoutEncoding: utf8,
    );
    if (r.exitCode != 0)
      throw StateError('git ${a.join(' ')} failed: ${r.stderr}');
    return r.stdout as String;
  }

  final String out = await (runGit ?? defaultRun)(<String>[
    'diff',
    '--cached',
    '--name-only',
    '--diff-filter=ACM',
    '-z',
  ], repoRoot);
  return parseStagedDart(out);
}

/// Outcome of install/uninstall.
enum HookResult {
  installed,
  updated,
  alreadyForeign,
  uninstalled,
  notInstalled,
  noGitDir,
}

/// Installs the hook into `<repoRoot>/.git/hooks/pre-commit`.
/// Never overwrites a foreign hook unless [force].
HookResult installHook(String repoRoot, {bool force = false, String? script}) {
  final Directory git = Directory('$repoRoot/.git');
  if (!git.existsSync()) return HookResult.noGitDir;
  final Directory hooks = Directory('${git.path}/hooks')
    ..createSync(recursive: true);
  final File f = File('${hooks.path}/pre-commit');
  HookResult res = HookResult.installed;
  if (f.existsSync()) {
    final bool ours = f.readAsStringSync().contains(hookMarker);
    if (!ours && !force) return HookResult.alreadyForeign;
    res = ours ? HookResult.updated : HookResult.installed;
  }
  f.writeAsStringSync(script ?? hookScript());
  if (!Platform.isWindows) Process.runSync('chmod', <String>['+x', f.path]);
  return res;
}

/// Like [installHook] but writes to the explicit hook file [f] (honours
/// `core.hooksPath` and worktrees). Never overwrites a foreign hook unless [force].
HookResult installHookFile(File f, {bool force = false, String? script}) {
  f.parent.createSync(recursive: true);
  HookResult res = HookResult.installed;
  if (f.existsSync()) {
    final bool ours = f.readAsStringSync().contains(hookMarker);
    if (!ours && !force) return HookResult.alreadyForeign;
    res = ours ? HookResult.updated : HookResult.installed;
  }
  f.writeAsStringSync(script ?? hookScript());
  if (!Platform.isWindows) Process.runSync('chmod', <String>['+x', f.path]);
  return res;
}

/// Removes [f] only if we wrote it.
HookResult uninstallHookFile(File f) {
  if (!f.existsSync() || !f.readAsStringSync().contains(hookMarker))
    return HookResult.notInstalled;
  f.deleteSync();
  return HookResult.uninstalled;
}

/// Removes the hook only if we wrote it.
HookResult uninstallHook(String repoRoot) {
  final File f = File('$repoRoot/.git/hooks/pre-commit');
  if (!f.existsSync() || !f.readAsStringSync().contains(hookMarker))
    return HookResult.notInstalled;
  f.deleteSync();
  return HookResult.uninstalled;
}
