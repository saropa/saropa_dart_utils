# CLI discovery path-join fix

Two tests in `extension/src/test/cli-policy.test.ts` failed on Windows because `discoverCli` joined posix-style bases (for example `/ext`) with the host `path.join`, which rewrote them to backslashes and no longer matched the injected `isFile`/`listDir` lookups. Discovery results therefore depended on the host OS instead of the base path.

## Report

- Cause: `path.join` in `extension/src/cli/cli-discovery.ts` (`cachedBinary` and the bundled-binary lookup in `discoverCli`) normalizes separators to the host style.
- Change: added a `joinLike` helper that joins with `path.win32` when the base contains a backslash and `path.posix` otherwise. Used for the cache root, cached version paths and the bundled path. The only other path use (`resolveDartLauncher`) already used `path.win32` explicitly.
- Edge cases checked: mixed-separator bases and UNC bases contain a backslash and use win32 joining (handles both separators); trailing separators are normalized by join; drive-letter paths with forward slashes join posix-style and keep their separators.
- Tests: added `joins paths in the base path separator style` (backslash base on win32, trailing-slash posix base). Ran `npx vitest run src/test/cli-policy.test.ts src/test/cli-integration.test.ts src/test/security.test.ts`: 40 passed, 7 skipped (cli-integration, needs a scanner binary), 0 failed.
- Changelog: defect is internal to test-injected lookups and Windows-host path style; no user-facing entry warranted.
