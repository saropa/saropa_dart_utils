/// Subcommands registered by the "wow" wiring group. Each command lives in its
/// own file under lib/src/commands/ and is added to the map below.
library;

import '../runner_api.dart';
import 'wow_ci.dart';
import 'wow_heatmap.dart';
import 'wow_helpers.dart';
import 'wow_hooks.dart';
import 'wow_pr.dart';
import 'wow_search.dart';
import 'wow_share.dart';
import 'wow_stats.dart';
import 'wow_verify.dart';
import 'wow_watch.dart';

Map<String, SubcommandRunner> wowCommands() => <String, SubcommandRunner>{
      'stats': StatsCommand(),
      'heatmap': HeatmapCommand(),
      'ci': CiCommand(),
      'hooks': HooksCommand(),
      'verify-equivalence': VerifyEquivalenceCommand(),
      'helpers': HelpersCommand(),
      'search': SearchCommand(),
      'share': ShareCommand(),
      'pr-description': PrDescriptionCommand(),
      'watch': WatchCommand(),
    };
