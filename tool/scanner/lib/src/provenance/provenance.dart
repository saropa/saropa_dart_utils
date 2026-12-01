/// Provenance layer for automated replacements. See WIRING.md.
library;

export 'comments.dart'
    show
        augmentWithProvenanceComments,
        CommentAugmentation,
        isProvenanceComment,
        maskProvenanceComments,
        provenanceCommentSpans,
        stripCommentsInTree,
        stripProvenanceComments,
        StripReport,
        kProvenanceEditKey;
export 'commands.dart' show provenanceMain, kProvenanceCommands;
export 'driver.dart';
export 'git_client.dart';
export 'git_session.dart';
export 'hashing.dart' show canonicalJson, digestOf, sha256Hex;
export 'manifest.dart';
export 'provenance_config.dart';
export 'revert.dart';
export 'verify_provenance.dart';
