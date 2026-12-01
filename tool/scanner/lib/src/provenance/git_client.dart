/// Git access via the `git` CLI only (no libgit2). [GitClient] is the seam:
/// [ProcessGitClient] shells out, [FakeGitClient] scripts answers for tests.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Outcome of one git invocation.
class GitResult {
  const GitResult(this.exitCode, this.stdout, this.stderr);
  final int exitCode;
  final String stdout;
  final String stderr;
  bool get ok => exitCode == 0;
  @override
  String toString() =>
      'git exit $exitCode: ${stderr.trim().isEmpty ? stdout.trim() : stderr.trim()}';
}

/// Runs git with the working directory [workDir].
abstract class GitClient {
  String get workDir;

  /// Runs `git <args>`; [stdin] is written as UTF-8. Never throws on non-zero.
  Future<GitResult> run(
    List<String> args, {
    String? stdin,
    Map<String, String>? env,
  });
}

/// Real implementation (`Process.start`).
class ProcessGitClient implements GitClient {
  ProcessGitClient(this.workDir, {this.executable = 'git'});

  @override
  final String workDir;
  final String executable;

  @override
  Future<GitResult> run(
    List<String> args, {
    String? stdin,
    Map<String, String>? env,
  }) async {
    final Process proc = await Process.start(
      executable,
      <String>['-c', 'core.quotepath=off', ...args],
      workingDirectory: workDir,
      environment: <String, String>{
        'GIT_TERMINAL_PROMPT': '0',
        'GIT_LITERAL_PATHSPECS': '1',
        'GIT_EDITOR': 'true',
        'LC_MESSAGES': 'C',
        ...?env,
      },
    );
    final Future<String> out = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final Future<String> err = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    try {
      if (stdin != null) proc.stdin.add(utf8.encode(stdin));
      await proc.stdin.close();
    } on Object {
      // git exited before reading stdin; the exit code tells the story
    }
    final int code = await proc.exitCode;
    return GitResult(code, await out, await err);
  }
}

/// Scripted client: first matching handler wins; every call is recorded.
class FakeGitClient implements GitClient {
  FakeGitClient({this.workDir = '/fake'});

  @override
  final String workDir;
  final List<List<String>> calls = <List<String>>[];
  final List<String?> stdins = <String?>[];
  final List<
    ({
      bool Function(List<String>) test,
      GitResult Function(List<String>, String?) answer,
    })
  >
  _handlers =
      <
        ({
          bool Function(List<String>) test,
          GitResult Function(List<String>, String?) answer,
        })
      >[];

  /// Answers calls whose args start with [prefix] (after the global `-c` pairs).
  void on(List<String> prefix, GitResult result) => onCall(
    (List<String> a) => _startsWith(a, prefix),
    (List<String> a, String? s) => result,
  );

  void onCall(
    bool Function(List<String>) test,
    GitResult Function(List<String>, String?) answer,
  ) => _handlers.add((test: test, answer: answer));

  /// True if a recorded call starts with [prefix].
  bool called(List<String> prefix) =>
      calls.any((List<String> a) => _startsWith(a, prefix));

  @override
  Future<GitResult> run(
    List<String> args, {
    String? stdin,
    Map<String, String>? env,
  }) async {
    calls.add(args);
    stdins.add(stdin);
    for (final h in _handlers) {
      if (h.test(args)) return h.answer(args, stdin);
    }
    return const GitResult(1, '', 'fake: no handler');
  }
}

bool _startsWith(List<String> a, List<String> prefix) {
  if (a.length < prefix.length) return false;
  for (int i = 0; i < prefix.length; i++) {
    if (a[i] != prefix[i]) return false;
  }
  return true;
}
