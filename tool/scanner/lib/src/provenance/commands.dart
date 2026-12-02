/// Command handlers for `comments strip`, `verify-provenance` and `revert`.
/// `cli.dart` forwards these subcommands to [provenanceMain].
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';

import 'comments.dart';
import 'git_client.dart';
import 'git_session.dart';
import 'provenance_config.dart';
import 'revert.dart';
import 'verify_provenance.dart';

const Set<String> kProvenanceCommands = <String>{
  'comments',
  'verify-provenance',
  'revert',
};

/// Returns the exit code (0 ok, 1 verification failed, 2 usage/tool error).
Future<int> provenanceMain(
  List<String> args, {
  String? root,
  StringSink? out,
  StringSink? err,
  GitClient? git,
}) async {
  final StringSink o = out ?? stdout;
  final StringSink e = err ?? stderr;
  if (args.isEmpty) {
    e.writeln('usage: saropa_scan comments strip | verify-provenance | revert');
    return 2;
  }
  final String cmd = args.first;
  final List<String> rest = args.sublist(1);
  try {
    switch (cmd) {
      case 'comments':
        final ArgParser p = ArgParser()
          ..addFlag('dry-run', negatable: false)
          ..addFlag('json', negatable: false)
          ..addOption('root');
        final ArgResults r = p.parse(rest);
        if (r.rest.isEmpty || r.rest.first != 'strip') {
          e.writeln(
            'usage: saropa_scan comments strip [path] [--dry-run] [--json]',
          );
          return 2;
        }
        final String dir = r.rest.length > 1
            ? r.rest[1]
            : (r['root'] as String? ?? root ?? '.');
        final StripReport s = stripCommentsInTree(
          dir,
          // WHY: ArgResults typed accessor instead of a raw `args['k'] as T` cast (require_null_safe_json_access).
          dryRun: r.flag('dry-run'),
        );
        if (r['json'] == true) {
          o.writeln(
            jsonEncode(<String, dynamic>{
              'dryRun': r['dry-run'],
              'removed': s.removedComments,
              'files': s.changed,
            }),
          );
        } else {
          o.writeln(
            '${r['dry-run'] == true ? 'would remove' : 'removed'} ${s.removedComments} '
            'provenance comment(s) in ${s.changed.length} file(s)',
          );
          for (final String f in s.changed) {
            o.writeln('  $f');
          }
        }
        return 0;
      case 'verify-provenance':
        final ArgParser p = ArgParser()
          ..addOption('rev', defaultsTo: 'HEAD')
          ..addOption('root')
          ..addOption('max-commits')
          ..addFlag('json', negatable: false)
          ..addFlag(
            'strict',
            negatable: false,
            help: 'Treat drift as failure.',
          );
        final ArgResults r = p.parse(rest);
        final GitClient g =
            git ?? ProcessGitClient((r['root'] as String?) ?? root ?? '.');
        final VerifyReport rep = await verifyProvenance(
          g,
          rev: r.option('rev') ?? '',
          maxCommits: int.tryParse('${r['max-commits']}'),
        );
        o.writeln(r['json'] == true ? jsonEncode(rep.toJson()) : rep.toText());
        return (rep.hasErrors || (r['strict'] == true && rep.hasDrift)) ? 1 : 0;
      case 'revert':
        final ArgParser p = ArgParser()
          ..addOption('run')
          ..addOption('rule')
          ..addOption('step')
          ..addOption('root')
          ..addFlag('dry-run', negatable: false)
          ..addFlag('allow-dirty', negatable: false)
          ..addOption(
            'sign',
            allowed: <String>['auto', 'always', 'never'],
            defaultsTo: 'auto',
          )
          ..addOption('sign-key');
        final ArgResults r = p.parse(rest);
        final GitClient g =
            git ?? ProcessGitClient((r['root'] as String?) ?? root ?? '.');
        final RevertReport rep = await revertScanCommits(
          g,
          GitOptions(
            enabled: true,
            allowDirty: r['allow-dirty'] == true,
            sign: SignMode.parse(r['sign']),
            signKey: r['sign-key'] as String?,
          ),
          RevertSelector(
            run: r['run'] as String?,
            rule: r['rule'] as String?,
            step: r['step'] as String?,
          ),
          dryRun: r['dry-run'] == true,
        );
        for (final ScanCommit c in rep.selected) {
          o.writeln(
            '${rep.dryRun ? 'would revert' : 'reverted'} ${c.sha.substring(0, 10)} ${c.subject}'
            '${rep.reverted[c.sha] == null ? '' : ' -> ${rep.reverted[c.sha]!.substring(0, 10)}'}',
          );
        }
        for (final String s in rep.skipped) {
          o.writeln('skipped $s');
        }
        return 0;
    }
  } on GitProvenanceError catch (x) {
    e.writeln(x);
    return 2;
  } on FormatException catch (x) {
    e.writeln('error: ${x.message}');
    return 2;
  } on ArgumentError catch (x) {
    e.writeln('error: ${x.message}');
    return 2;
  }
  e.writeln('unknown provenance command "$cmd"');
  return 2;
}
