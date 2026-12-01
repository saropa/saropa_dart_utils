/// Subcommands registered by the "wow" wiring group. Each command lives in its
/// own file under lib/src/commands/ and is added to the map below.
library;

import '../runner_api.dart';

Map<String, SubcommandRunner> wowCommands() => <String, SubcommandRunner>{};
