// Feature 3: pre-commit hook installer scanning only staged Dart files.
// CLI: saropa_scan hook install|uninstall [--force]
import 'dart:convert';
import 'dart:io';

/// Marker so we only ever overwrite/remove hooks we wrote.
const String hookMarker = '# saropa_scan pre-commit hook';

/// Hook script body (POSIX sh). Scans staged files only; blocks on exit 1.
String hookScript({String command = 'dart run saropa_scan scan --format text --files'}) => '''#!/bin/sh
$hookMarker
files=\$(git diff --cached --name-only --diff-filter=ACM -z | tr '\\0' '\\n' | grep '\\.dart\$')
[ -z "\$files" ] && exit 0
echo "\$files" | xargs $command
status=\$?
if [ \$status -eq 1 ]; then
  echo "saropa_scan: replaceable code found in staged files. Fix, or commit with --no-verify." >&2
fi
exit \$status
''';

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
    final ProcessResult r = await Process.run('git', a, workingDirectory: cwd, stdoutEncoding: utf8);
    if (r.exitCode != 0) throw StateError('git ${a.join(' ')} failed: ${r.stderr}');
    return r.stdout as String;
  }

  final String out = await (runGit ?? defaultRun)(<String>[
    'diff', '--cached', '--name-only', '--diff-filter=ACM', '-z',
  ], repoRoot);
  return parseStagedDart(out);
}

/// Outcome of install/uninstall.
enum HookResult { installed, updated, alreadyForeign, uninstalled, notInstalled, noGitDir }

/// Installs the hook into `<repoRoot>/.git/hooks/pre-commit`.
/// Never overwrites a foreign hook unless [force].
HookResult installHook(String repoRoot, {bool force = false, String? script}) {
  final Directory git = Directory('$repoRoot/.git');
  if (!git.existsSync()) return HookResult.noGitDir;
  final Directory hooks = Directory('${git.path}/hooks')..createSync(recursive: true);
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

/// Removes the hook only if we wrote it.
HookResult uninstallHook(String repoRoot) {
  final File f = File('$repoRoot/.git/hooks/pre-commit');
  if (!f.existsSync() || !f.readAsStringSync().contains(hookMarker)) return HookResult.notInstalled;
  f.deleteSync();
  return HookResult.uninstalled;
}
