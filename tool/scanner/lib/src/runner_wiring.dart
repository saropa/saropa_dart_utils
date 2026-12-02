/// Registers optional subcommands. Groups live in lib/src/commands/group_*.dart
/// so independent workstreams never edit the same file.
library;

import 'commands/group_diag.dart';
import 'commands/group_libmatch.dart';
import 'commands/group_provenance.dart';
import 'commands/group_tests.dart';
import 'commands/group_ulf.dart';
import 'commands/group_wow.dart';
import 'runner_adapters.dart';
import 'runner_api.dart';

/// Optional subcommand runners, keyed by command name.
Map<String, SubcommandRunner> optionalRunners() => <String, SubcommandRunner>{
      'fix': FixCommand(),
      ...diagCommands(),
      ...wowCommands(),
      ...provenanceCommands(),
      ...libmatchCommands(),
      ...testsCommands(),
      ...ulfCommands(),
    };
