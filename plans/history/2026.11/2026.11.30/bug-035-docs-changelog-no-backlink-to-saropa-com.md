# BUG-035: `CHANGELOG.md` — no backlink to saropa.com

**File:** `CHANGELOG.md`, `CHANGELOG_HISTORY.md`, `pubspec.yaml`
**Severity:** Low
**Category:** Documentation
**Status:** Closed

<!-- Status values: Open → Investigating → Fix Ready → Closed -->

---

## Summary

The changelog and package metadata of saropa_dart_utils carry no link to saropa.com. saropa.com will publish each tool's full changelog as web pages at `https://saropa.com/developers/<slug>/changelog/` (current major) and `https://saropa.com/developers/<slug>/changelog/<N>.x/` (older majors), with per-release anchors such as `#v9-8-3`. The same text also lives on GitHub, pub.dev and the VS Code Marketplace, and those sites do not allow a canonical pointing elsewhere. With no link back, every mirror copy competes with the saropa.com page instead of pointing at it, so Google has no signal that saropa.com is the original. Background: `D:\src\saropa.com\plans\PLAN_DEVELOPER_CHANGELOGS.md`, section "Being treated as the original source".

---

## Attribution Evidence

```bash
grep -rn "saropa.com/developers" CHANGELOG.md CHANGELOG_HISTORY.md pubspec.yaml
grep -n "^homepage" pubspec.yaml
ls scripts/modules/version_changelog.py scripts/publish.py
```

Findings on 2026-11-26: no `saropa.com/developers` match. `pubspec.yaml` line 7 is `homepage: https://app.saropa.com`. Both tooling files exist. Next free bug number is 035 (highest filed: BUG-034 under `plans/history/`; `bugs/` holds no BUG files).

---

## Blocked on

Do not ship any saropa.com link until that URL returns HTTP 200. The pages are not live yet as of 2026-11-26. Check before merging:

```bash
curl -sI https://saropa.com/developers/saropa-dart-utils/changelog/
curl -sI https://saropa.com/developers/
```

Every URL must answer `HTTP/... 200`. A 404 means the link is not shippable.

---

## Fix

### a. Header line

Add one line to `CHANGELOG.md` directly under the title/intro, above the first version heading and outside the HTML maintenance comment:

> Full release history: <https://saropa.com/developers/saropa-dart-utils/changelog/>

### b. Per-release link

The release-overview convention currently ends each release's opening line with `[log](https://github.com/saropa/saropa_dart_utils/blob/vX.Y.Z/CHANGELOG.md)`. Add a second link after it to `https://saropa.com/developers/<slug>/changelog/#vX-Y-Z`, for example `[log](https://github.com/saropa/saropa_dart_utils/blob/v1.2.3/CHANGELOG.md) · [saropa.com](https://saropa.com/developers/<slug>/changelog/#v1-2-3)`. The convention text lives in the maintenance comment of `CHANGELOG.md` (line 16); existing entries such as the 2.0.0 line (line 45) end with the GitHub `[log]` link.

Anchor rule: take the version, replace every dot with a hyphen, prefix `v` (`9.8.3` becomes `#v9-8-3`). Entries moved to `CHANGELOG_HISTORY.md` use `/changelog/<N>.x/#vX-Y-Z`.

Update the maintenance-comment instructions (or the header note, where no maintenance comment exists) AND the tooling and its tests:

- `scripts/modules/version_changelog.py`
- `scripts/publish.py`

### c. Package metadata

- `pubspec.yaml` line 7: `homepage: https://app.saropa.com` becomes `homepage: https://saropa.com/developers/`.
- Keep `repository:` / `issue_tracker:` as they are. `documentation:` (pub.dev dartdoc) is unchanged.

### d. Optional, owner decision: archives live only on saropa.com

Replace `CHANGELOG_HISTORY.md` with one line linking to the saropa.com archive pages (`https://saropa.com/developers/saropa-dart-utils/changelog/<N>.x/`). That leaves saropa.com the only full copy of older releases.

Cost: no in-repo search of old releases, and any code that reads or writes `CHANGELOG_HISTORY.md` (check `scripts/modules/version_changelog.py` and `scripts/publish.py`) has to change. Owner decision; not part of the minimum fix.

---

## Acceptance

- The header link and the per-release links resolve (HTTP 200).
- The `pubspec.yaml` homepage shows on pub.dev after the next publish.
- The tooling tests pass: the tests for `scripts/modules/version_changelog.py` (and `scripts/publish.py` where covered).

---

## Resolution

- Section a: header link added to `CHANGELOG.md`.
- Section b: implemented as REPLACEMENT of the GitHub links with saropa.com links (owner ruling), in `CHANGELOG.md`, `CHANGELOG_HISTORY.md`, the maintenance comment and the publish tooling. Tests: `scripts/tests/test_version_changelog.py`.
- Section c: `pubspec.yaml` homepage is `https://saropa.com/developers/`. Visible on pub.dev only after the next publish.
- Section d: not done (owner decision).
