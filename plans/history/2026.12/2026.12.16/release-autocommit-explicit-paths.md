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
