# Platform handoff (files owned by another agent)

- progress.dart (~161): `stderr.hasTerminal` is true on legacy Windows consoles without VT. Also require `stderr.supportsAnsiEscapes`; honour `NO_COLOR` and `TERM=dumb`.
- scan.dart `gitChangedFiles` (~467): run git with `-c core.quotepath=off` and `-z` (`diff --name-only -z`, `ls-files -z`), split on NUL, do not `trim()` names. Quoted non-ASCII names are currently dropped.
- cache.dart:126 / clones/similarity/graph.dart:162: temp+`renameSync` can throw on Windows when AV/editor holds the target; retry 3x and use a unique tmp name (graph.dart uses a fixed `.tmp`).
- discovery/config globs: case-sensitive matching and no NFC normalisation (macOS/Windows); add a `caseSensitive` flag.
- Note: hook `--command` is now run quoted when it is one existing file, else word-split; commands with spaces in a path plus args still need the path pre-quoted by the user.
