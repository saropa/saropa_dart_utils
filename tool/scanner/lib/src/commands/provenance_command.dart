/// Shared adapter: a CLI subcommand that forwards to `provenanceMain`.
library;

import 'package:args/args.dart';

import '../provenance/provenance.dart';
import '../runner_api.dart';

/// Forwards `saropa_scan <name> ...` to the provenance command handler.
class ProvenanceCommand implements SubcommandRunner {
  ProvenanceCommand(
    this.name,
    this.description, {
    this.flags = const <String>[],
    this.options = const <String>[],
  });

  @override
  final String name;
  @override
  final String description;

  /// Boolean flag names (without `--`).
  final List<String> flags;

  /// Options that take a value (without `--`).
  final List<String> options;

  @override
  void configure(ArgParser parser) {
    parser.addFlag('help', abbr: 'h', negatable: false);
    for (final String f in flags) {
      parser.addFlag(f, negatable: false);
    }
    for (final String o in options) {
      parser.addOption(o);
    }
  }

  @override
  Future<int> run(ArgResults args, RunContext c) {
    final List<String> argv = <String>[name];
    for (final String f in flags) {
      if (args[f] == true) argv.add('--$f');
    }
    for (final String o in options) {
      final Object? v = args[o];
      if (v != null) argv.addAll(<String>['--$o', '$v']);
    }
    argv.addAll(args.rest);
    return provenanceMain(argv, root: c.root, out: c.out, err: c.err);
  }
}
