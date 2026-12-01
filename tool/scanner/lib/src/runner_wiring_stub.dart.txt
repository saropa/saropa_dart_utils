/// Registers optional subcommands. Edit when WS-B / WS-C runners land:
///
///   import 'fix/fix_runner.dart' as fix;        // exposes createFixRunner()
///   import 'clones/clone_runner.dart' as dupes; // exposes createDupesRunner()
///
/// and return `fix.createFixRunner()` / `dupes.createDupesRunner()` below.
library;

import 'runner_api.dart';

/// Optional subcommand runners, keyed by command name.
Map<String, SubcommandRunner> optionalRunners() => <String, SubcommandRunner>{
      'fix': MissingRunner('fix', 'WS-C lib/src/fix/fix_runner.dart'),
      'dupes': MissingRunner('dupes', 'WS-B lib/src/clones/clone_runner.dart'),
    };
