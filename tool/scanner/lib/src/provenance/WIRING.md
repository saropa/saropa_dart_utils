# Wiring the provenance layer

Everything lives in `lib/src/provenance/` (import `provenance.dart`). Nothing else was edited. Four hook points:
`config.dart`, `cli.dart` (flags + three new subcommands), the `fix` command body, and the matcher (mask comments).

## 1. Config keys (`saropa_scan.yaml`)

```yaml
provenance:
  comment: brief          # off | brief | full          (default brief)
  placement: above        # above | eol                 (default above)
  manifest: true          # write .saropa_scan/provenance/<runId>.json (default true)
  git:
    enabled: false        # true == always pass --git
    branch: false         # true or a name; true => saropa-scan/<yyyyMMddTHHmmssZ>
    commitPer: run        # rule | cluster | run
    allowDirty: false
    sign: auto            # auto (git config) | always | never
    signKey: null
    notes: true           # git notes --ref=saropa_scan
    commitManifest: true  # git add -f the manifest into the commit
    coAuthors: []         # ["Name <mail>"]
```

`config.dart`: read the decoded `provenance:` map and expose `ProvenanceConfig.fromMap(yaml['provenance'] as Map?)`.
It is NOT part of the findings cache key (it only affects `fix`).

## 2. CLI

In the `fix` parser: `ProvenanceConfig.addFlags(fixParser);` adds `--provenance-comment off|brief|full`,
`--comment-placement above|eol`, `--[no-]provenance-manifest`, `--git`, `--branch [name]`, `--commit-per rule|cluster|run`,
`--allow-dirty`, `--sign auto|always|never`, `--sign-key`, `--[no-]notes`, `--co-author` (repeatable).
Note `--branch` takes a value; pass `--branch auto` for the default name. Then
`final prov = ProvenanceConfig.fromArgs(results, ProvenanceConfig.fromMap(yamlMap));`.
Any of `--git/--branch/--commit-per` turns git on; without them no git command is ever run (only comments + manifest).

Three new top-level subcommands, all forwarded to one function (exit code = return value):

```dart
if (kProvenanceCommands.contains(name)) return provenanceMain(argv, root: rootDir);
```

* `saropa_scan comments strip [path] [--dry-run] [--json]`
* `saropa_scan verify-provenance [--rev <ref>] [--strict] [--json] [--root dir]`  (exit 1 on tampering; `--strict` also on drift)
* `saropa_scan revert (--run <id> | --rule <id> | --step <id>) [--dry-run] [--allow-dirty] [--sign ...]`

## 3. The `fix` command body

Replace the direct `FixRunner().run(...)` call (non-`--undo` path) with ONE call:

```dart
final rep = await runFixWithProvenance(
  root: root, findings: findings, config: prov,
  tool: ToolContext(toolVersion: toolVersion, catalogHash: catalogDigest(catalogDir)),
  maxSafety: safety, rules: ruleSet, dryRun: dryRun,
  rescan: prov.git.enabled && prov.git.commitPer != CommitPer.run ? () => scanAgain() : null,
  onWarning: log.warn,
);
// rep.steps[i].fix is the FixResult (diff, skipped, changedFiles); .commit has sha/warnings; rep.branch.
```

Catch `GitProvenanceError` (has `.code`, `.message`, `.hint`): print `toString()`, exit 2. The working tree keeps the edits and
the undo journal exists, so the message already names `fix --undo --run-id X`.

What `runFixWithProvenance` does, if you prefer to inline it (FixRunner hook points):

1. BEFORE `FixRunner.run`: `augmentWithProvenanceComments(findings, readSource:, mode:, placement:)` (pure; adds one
   zero-width edit per finding at a safe site; identical edits at one site are de-duplicated by FixRunner; FixRunner accepts
   or drops the comment with its finding). In dry-run it is applied too so `--dry-run` diffs show the comments.
2. AFTER `run`: `appliedFindings(findings, result, maxSafety:, rules:)`, `readRunBytes(root, result.runId)` (reads the undo
   journal), `GitSession.blobIds`, `buildManifest` -> `sealManifest` -> `writeManifest`.
3. Git (only with `--git`): `GitSession.preflight(targetFiles)` BEFORE touching files, optional `createBranch`, then
   `commitStep` after each step. `commit-per rule|cluster` runs FixRunner once per step (a commit can only contain
   whole-file states), so findings of later steps are stale: pass `rescan` (a re-scan with the same filters). Without it
   later steps log a warning and rely on FixRunner's stale checks.

`FixResult` has no list of applied findings; `appliedFindings` derives it (all findings with a fix that pass the
safety/rule filters and are absent from `result.skipped`). Adding `applied` to `FixResult` would remove the guesswork.

## 4. Scanner must ignore its own comments (matcher / scan.dart / suppress.dart)

Run regex/token matchers on `maskProvenanceComments(source)` (same length, same offsets) instead of `source`; the
`(was: x ?? '')` text would otherwise match the very rule it replaced. `Suppressions.parse` must keep reading the ORIGINAL
text. `isProvenanceComment(lexeme)` is the predicate for token based matchers. AST based matching never sees comments.
The mask is a no-op (returns the same string) when the file has no `saropa_scan` substring.

## 5. Comment formats

```
// saropa_scan: string.orEmpty (was: x ?? '') [a1b2c3d]       brief; above the statement (or eol with placement: eol)
// saropa_scan: string.orEmpty [a1b2c3d]                        full: header ...
// saropa_scan-was: x ??                                        ... plus the original lines (max 30, 200 cols each)
```

`[tag]` = first 7 hex of SHA-256(rule, before, after): stable, content based. Placement rules: the comment line goes above the
innermost non-block statement containing the edit (or above the edit line for declarations/arrow bodies), indented like that
line; if that spot is inside a multi-line string or block comment it climbs above it; never inserted inside another edit.
`eol` is used only for single-line edits on lines with no other comment and not inside a string, else `above`.
`dart format` keeps these lines unchanged (tested). Idempotence: no comment for no-op edits, none when the same `[tag]` is
already within 3 lines above, and a finding whose result is already in place is a no-op for FixRunner.
`comments strip` removes whole standalone lines and trailing comments; strings that merely contain the text are untouched
(real comment tokens only).

## 6. Git behaviour

* Preconditions (all via `git` CLI): inside a work tree; HEAD on a branch (detached refused); no merge / rebase / am /
  cherry-pick / revert in progress (worktree-aware via `rev-parse --git-path`); clean tracked files unless
  `--allow-dirty`; even with `--allow-dirty` a file the fix modifies must be unmodified (staged or not).
  A repo with no commits works (staged-new files do not count as dirty).
* Commits are `git commit --only` with the exact path list (from a NUL-separated `--pathspec-from-file`, so no argument
  limits and any file name, `core.quotepath=off`, `GIT_LITERAL_PATHSPECS=1`). Unrelated staged changes stay staged and
  uncommitted. Files outside the repo, in submodules, untracked or ignored are fixed on disk but NOT committed (reported in
  `CommitOutcome.excluded` and as warnings). Needs git >= 2.25 for >~20k characters of paths.
* Paths are relative to the scan root (the git working dir), which may be a subdirectory of the work tree.
* Message: subject <= 72 chars, body (rules, assurance, first 30 files), trailers:
  `Saropa-Scan-Rule:` (one per rule), `Saropa-Scan-Run:` (session id = `yyyyMMddTHHmmssZ`), `Saropa-Scan-Step:`
  (manifest file stem: the session id, or `<session>-NN` when several commits), `Saropa-Scan-Assurance:`,
  `Saropa-Scan-Catalog: sha256:...`, `Saropa-Scan-Manifest: sha256:<digest>`, optional `Co-authored-by:`.
  All values are single-lined (no trailer injection).
* Notes: `git notes --ref=saropa_scan` JSON: rule(s), run, step, tool+catalog versions, manifest digest/path, per-file
  hashes, per-edit records, `hookModified`, `signed`. Query: `git log --notes=saropa_scan`. **Notes are not pushed or
  fetched by default and are lost by squash-merges and by rebases unless configured.** Push/fetch explicitly:
  `git push origin refs/notes/saropa_scan`, `git fetch origin refs/notes/saropa_scan:refs/notes/saropa_scan`;
  keep them across rebase/amend with `git config notes.rewriteRef refs/notes/saropa_scan`. Trailers and the committed
  manifest live in the commit itself, so they survive anything that keeps the commit (rebase, cherry-pick, merge) but
  not a squash that rewrites the message; the tool never relies on notes for verification.
* Never: `--no-verify`, push, amend, reset of user state, history rewrite. User hooks run (`core.hooksPath` respected). A
  failing hook, failing signature, or any commit error stops the run, un-stages the manifest, leaves every edit on disk
  and names the undo command. A hook that edits files after the tool wrote them is detected (leftover diff, or committed
  blob != expected) and surfaced as warning + `hookModified` in the note; verification reports `hook-modified`, not tampered.
* Signing: `--sign auto` = whatever git is configured to do (`commit.gpgsign`, `gpg.format=openpgp|ssh|x509`), `always` =
  `-S[key]`, `never` = `--no-gpg-sign`. Failure while signing is detected (git's own error text + expectation) and
  reported as `signingFailed`.
* `--branch`: `git checkout -b saropa-scan/<ts>` (name validated with `check-ref-format`, existing branch refused).

## 7. Provenance manifest and `verify-provenance`

`.saropa_scan/provenance/<stepId>.json` (usually git-ignored; force-added into the commit so `git show <rev>:...` works):
`schema, runId, session, step, createdAt, tool{name,version}, catalog{hash,version}, rules, assurance[],
files[{path, beforeHash, afterHash, afterBlob}], edits[{file, ruleId, range, assurance, beforeHash, afterHash}], digest`.
Hashes are `sha256:` over raw bytes (edit hashes: over the replaced / replacement text). `afterBlob` is the git blob id
(post clean-filter, so autocrlf cannot cause false alarms). `digest` = SHA-256 of the canonical JSON (sorted keys, no
whitespace, UTF-8, no floats) of the manifest without the `digest` field, repeated in the trailer.

`verify-provenance --rev R` walks commits reachable from R that carry `Saropa-Scan-Manifest`, and per commit:
recomputes the manifest digest and compares it with the trailer (else `tampered`), compares each file's blob in the
scan commit with the manifest (else `tampered`, or `hook-modified`), then compares the blob at R (else `drifted`: edited
after the scan, not an integrity violation). Missing manifest -> `manifest-missing` (error). Exit 1 on errors.

**What this proves**: the commit's recorded manifest is internally consistent, matches the trailer, and the scan commit
contains exactly the file contents the tool recorded; later changes are visible as drift. It detects accidental or lazy
tampering (edited manifest, swapped file contents, truncated history of a step).
**What it does NOT prove**: who ran the tool or who made the commit (a person can hand-edit code, regenerate a consistent
manifest and commit with matching trailers), that the tool was unmodified, or that the code is correct. The manifest and
trailers are plain data inside an unsigned commit. Authenticity and authorship come only from real git signing
(`--sign always`, ssh or gpg), which covers the message (trailers) and tree, hence the manifest digest and blob ids.
Use both: signature = who/when, manifest = what the tool claims it changed.

## 8. Undo

`saropa_scan revert --run <session> | --rule <id> | --step <id>`: finds commits reachable from HEAD by trailer
(newest first), skips ones already reverted (`This reverts commit <sha>`), refuses a multi-rule commit for `--rule`,
runs `git revert --no-edit` per commit (history only grows; revert commits carry no scan trailers). On conflict it runs
`git revert --abort`, reports the commits already reverted and stops. Same preconditions as fix (clean tree, branch
checked out); `--sign` is passed through. The pre-commit (non-git) undo remains `fix --undo`.

## 9. Tests

`test/provenance/*.dart`: real temp git repos (init/worktree/submodule/hooks/merge state/fake gpg program), FixRunner
composition, `dart format` stability, tamper/drift scenarios. Real ssh signing test auto-skips without `ssh-keygen`.

## 10. Status of the wiring (done) and what is left for other owners

Done: `FixCommand` (runner_adapters.dart) calls `runFixWithProvenance` as the only fix path; flags `--comment off|brief|full`
(alias `--provenance-comment`; config `provenance.comment`), `--commit-per`, `--branch [auto|name]` (value required: `--branch auto`),
`--sign`, `--allow-dirty`, `--[no-]git` (`--no-git` beats config), `--limit N`, `--low-priority`. `FixResult.applied` lists the applied
finding maps; a fix that breaks syntax is rolled back alone (others in the file stay). `provenanceCommands()` registers `comments`,
`verify-provenance`, `revert` (they accept `--root`). `cli.dart` needs no change for them (optionalRunners spreads the group).
Provenance config is read from `saropa_scan.yaml` by FixCommand itself (`ScanConfig` is untouched).

Still needed in the matcher owner's files (not edited here):
* `scan.dart` (~line 121, `final src = utf8.decode(bytes)`): keep `src` for `Suppressions.parse`, but hand the matcher
  `final scanSrc = maskProvenanceComments(src);` (import `provenance/provenance.dart`; same length/offsets, returns `src`
  itself when it has no `saropa_scan` substring). Token matchers may use `isProvenanceComment(lexeme)` instead.
* Until then the scanner can re-match the `(was: ...)` text of its own comments on a rescan between `--commit-per` steps.
