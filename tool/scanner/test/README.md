# Scanner tests

~2,100 tests. The default run is the **fast suite** (about 45 s, ~500 MB peak RSS at `-j 2`). Heavy tests carry tags and are skipped by default (see `dart_test.yaml`); skipped tests still appear in the report.

## Running

| Goal | Command |
| --- | --- |
| Fast suite (default) | `dart test` or `tool/test_all.sh fast` (`.ps1` on Windows) |
| Everything, lowest memory | `dart test -P all -j 1` or `tool/test_all.sh all` |
| Only the heavy tests | `tool/test_all.sh slow` |
| CI | `dart test -P ci` (everything, `-j 2`) |
| One area | `dart test test/catalog` or `dart test test/e2e -P all` |
| One test | `dart test test/cli_test.dart -P all --plain-name 'baseline'` |

`-P all` is a preset that sets `run_skipped: true`, so tagged tests run; `--run-skipped` does the same. Run a single tag with `-t slow -P all`.

## Tags

- `slow`: over 10 s or heavy (5k-file benchmark, real SIGTERM, real git history, e2e over `demo/`, harnesses that compile with `dart`).
- `exec`: spawns external processes (`dart`, `git`, the CLI binary, `renice`).
- `git`: needs real git repositories.
- `network`: touches the network (none today; must be skipped by default).
- `memory`: peak RSS above 300 MB.

Tag a whole file with `@Tags(['slow', 'exec'])` above `library;` at the top, or one test with `test('x', tags: ['slow'], ...)`. Keep the embedded-catalog freshness test (`test/cli_core/catalog_embed_test.dart`) untagged: it must run in the fast suite.

## Memory guidance (CI and agents)

- Agents: run `-j 1` for anything heavy, never two `dart test` processes at once, and prefix with `nice -n 10`. Exit 137 means the kernel OOM killer.
- The slow suite spawns child `dart` processes (each 150-300 MB). `-P all` forces `-j 1`; override only on big machines.
- Prefer the fast suite plus the one area you changed.

## Regenerating

- Goldens: `UPDATE_GOLDEN=1 dart test test/e2e -P all`, then review the diff.
- Embedded catalog (after editing `assets/catalog` or the verification report): `dart run tool/gen_embed.dart`.

## Writing tests

Use `Directory.systemTemp.createTempSync(...)` plus `addTearDown` for every temp dir; restore `Directory.current` and any env/static caches in `tearDown`; no fixed ports; no wall-clock assertions tighter than a few hundred ms. Tests whose result depends on the process's own nice value (`governor/system_test.dart`) fail when the suite is started with `nice`.

See `plans/scanner/research/18_test_suite_health.md` for the profile behind these tags. The extension suite (`extension/`, vitest) has no concurrency limit configured.
