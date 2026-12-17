# Release auto-commit: explicit staging paths

The release script's commit step ran `git add -A`, which swept unrelated work-in-progress and untracked files into the release commit. Commit 518f6d9 replaced it with an explicit path list (`_release_paths` in `scripts/modules/workflow.py`), but the list omitted `CHANGELOG_HISTORY.md` (rewritten by the old-major link sweep) and passed git's octal-escaped quoting of non-ASCII names straight to `git add`.

## What changed
- 518f6d9: `_release_paths` helper; `git add -- <paths>`; commit step skipped when nothing changed; `extension/.vscodeignore` excludes `__pycache__` and `.pytest_cache`; `require_url_validation` ignore in `lib/url/url_extensions.dart` now states its reason; CHANGELOG entry.
- Follow-up: `CHANGELOG_HISTORY.md` added to the candidate list; `git status` run with `core.quotepath=off`; new `scripts/tests/test_release_paths.py` (temp git repo, no network); CHANGELOG entry extended.

## Tests run
- `D:\Tools\Python\Python314\python.exe -I scripts/tests/test_release_paths.py`: 2 passed.
- `flutter test test/url/url_extensions_test.dart --no-pub`: 162 passed.
- `dart test` is unavailable for this package (no `test` dev dependency; `flutter_test` is used).

## Residual risk
- Any modified tracked `.dart` file is staged, because formatter output cannot be distinguished from unrelated edits; a dirty `.dart` file at release time still enters the release commit.
- `extension/README.md` and `extension/CHANGELOG.md` copies (docs sync) are not staged; they are untracked in git, so the omission is intended but unverified against the VSIX packaging flow.
- Rename entries (`old -> new`) in porcelain output are not parsed; none are expected from release writers.

## Finish Report (2026-12-16)

Follow-up hardening and refactor of the release auto-commit staging.

### What changed
- `_release_paths` parses `git status --porcelain -z`: rename entries yield the new path; the old path is added only when still tracked (a staged rename already records the deletion, and `git add` on it would fail). `-z` also removes the dependence on `core.quotepath` for non-ASCII names.
- The hard-coded candidate list was replaced by `scripts/modules/release_manifest.py` (`register`, `registered`, `clear`). `release_flow.py` registers paths at each writer: version files, `CHANGELOG.md`, `CHANGELOG_HISTORY.md` (old-major link sweep), `example/pubspec.yaml`. Formatter-changed `.dart` files are still discovered through `git diff`. An empty manifest returns no paths, so the commit step still warns and skips.
- `scripts/tests/test_release_paths.py` grew from 2 to 10 tests: non-ASCII modified/untracked files, staged renames (ASCII and non-ASCII), unregistered files excluded, empty manifest, de-duplication, and an end-to-end `git add` plus commit leaving a clean tree.

### Packaging finding
- `extension/README.md` and `extension/CHANGELOG.md` are copies of the root files produced by `scripts/modules/extension.py` `sync_docs` (npm `sync-docs`, run from `vscode:prepublish`), with links rewritten and untrusted SVG badges stripped. They are listed in `extension/.gitignore` and are generated at VSIX build time, so they must not be committed or staged; the VSIX contains them because `.vscodeignore` does not exclude them.

### Tests run
- `D:\Tools\Python\Python314\python.exe -I scripts/tests/test_release_paths.py`: 10 passed.
- Import of `modules.release_flow`: succeeded.

### Unverified
- A full release run (`scripts/publish.py`) was not executed; manifest registration in `release_flow.py` is covered only by import and by the unit tests of `_release_paths`.
