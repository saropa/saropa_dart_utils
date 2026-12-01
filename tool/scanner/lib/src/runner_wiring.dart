/// Registers optional subcommands (`fix` from WS-C, `dupes` from WS-B).
///
/// If lib/src/fix/fix_runner.dart or lib/src/clones/clone_runner.dart is
/// missing, replace this file with runner_wiring_stub.dart.txt.
library;

import 'runner_adapters.dart';
import 'runner_api.dart';

/// Optional subcommand runners, keyed by command name.
Map<String, SubcommandRunner> optionalRunners() => <String, SubcommandRunner>{
      'fix': FixCommand(),
      'dupes': DupesCommand(),
    };
