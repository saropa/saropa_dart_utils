/// Subcommands registered by the "tests" group (see lib/src/commands/group_*.dart).
library;

import '../runner_api.dart';
import 'tests_command.dart';

Map<String, SubcommandRunner> testsCommands() => <String, SubcommandRunner>{
      'tests': TestsCommand(),
      'upstream': UpstreamCommand(),
    };
