# Extension scanner self-setup

The "Find opportunities" and "Find repeated code" commands failed with "Could not find package saropa_scan" because no scanner binary was discoverable (no bundled bin/, none on PATH, no cached download, and the scanner-v0.1.0 release was never published). The dart-run fallback also ran outside the package directory, so it could not resolve the package either.

## Changes

- 4dc7d88: Activity Bar container for the extension.
- 70aeb70: additional actions.
- 3560d12, 9b7b4b5, c201a39: dart-run working-directory fix; the package name must be `saropa_scan` before `tool/scanner` is used as the dart-run cwd.
- f4dfe46, d58b922: bundle the scanner executable and scanner source into the VSIX; harden the executable staleness check.
- 63bdbcd: self-build flow that builds the scanner from source when no binary is available.
- 29b83b1: `saropaUtils.setupScanner` command declared; manifest test updated for the Activity Bar container.
- a7cbe46: hardening of the build-from-source path:
  - Workspace Trust gate.
  - Build only from bundled source.
  - Content-hash cache key.
  - Build in a copy.
  - Atomic rename into place.
  - Per-hash consent.
  - dart.bat invoked with a relative `-o`.

## Review findings

An independent review found 10 issues. The two critical ones:

1. The build ignored Workspace Trust, so an untrusted workspace could trigger a build. Resolved by gating the build on Workspace Trust.
2. Cache poisoning through a version-keyed cache: a stale or planted binary was reused under the same version. Resolved by keying the cache on a content hash of the bundled source, building in a copy, renaming atomically, and requiring consent per hash. Builds use only the bundled source, never workspace source.

The remaining 8 were addressed in a7cbe46 (build-from-bundled-source-only and the dart.bat relative `-o` among them).

## Verification

- `vitest run` (extension): 21 test files passed, 1 skipped (cli-integration, 7 tests skipped). 219 tests passed, 7 skipped, 0 failed.
- `tsc --noEmit` (app config): clean.
- `tsc --noEmit -p tsconfig.test.json`: clean.

Not run:
- A real dart build inside VS Code.
- A real `vsce package`.
- CI workflow changes.
- A hash-triggered rebuild.
- The SDK-upgrade path.

## Open items

- The scanner-v0.1.0 GitHub release is not published, so the download step still returns 404 and falls through to the build.
- There is no l10n bundle, so the setup strings are English only.
- Windows rename onto an existing folder fails with EPERM; the code keeps the existing exe and cleans its work folder (verified, see Hardening verification). The locked-running-exe case at rename time is unverified.
- An empty build-tmp folder remains after each build (known issue).
- A compile of the working tree failed once with exit code 254 from sources outside HEAD; cause not investigated.

## Hardening verification

1. CI: commit f49755a added actions/setup-python@v5 (Python 3.12) to the three packaging jobs in extension.yml and release-scanner.yml, because the vscode:prepublish step runs bundle_scanner.py and no job had Python. The workflows were not run.
2. Packaging: `vsce package` produced a 9.43 MB VSIX with 234 entries, containing bin/win32-x64/saropa_scan.exe and scanner-src/ (222 files: pubspec.yaml, pubspec.lock, lib/, bin/). The VSIX contains no node_modules/, .dart_tool/, secrets, or source maps.
3. bundle_scanner.py: the second run reported "up to date". A source edit triggered a rebuild that took 39.5s. Restoring the file left the tree clean. The dart-version contribution to the hash was verified by calling content_hash() with two different version strings. No real SDK upgrade was tested.
4. Real self-build using real Dart outside VS Code:
   - Build took 41s; exe is 20.6 MB; `--help` exit code 0; cached reuse 0.1s.
   - Two concurrent builds both succeeded (45s, no EBUSY/EPERM).
   - A forced rename onto an existing folder failed with EPERM, but the code kept the existing exe and cleaned its work folder.
   - A relative -o path works.
   - A storage path containing a space and non-ASCII characters works.
   - UNVERIFIED: the locked-running-exe case at rename time.
   - Known issue: an empty build-tmp folder remains after each build.
5. HEAD (a195a75) compiles with `dart compile exe` in 37s. A later compile of the working tree failed once with exit code 254 from sources outside HEAD. Cause not investigated.
