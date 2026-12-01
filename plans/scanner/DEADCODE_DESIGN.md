# Dead code: scope note

## Already covered (do not rebuild)
- Dart analyzer: `unused_element`, `unused_field`, `unused_import`, `unused_local_variable`, `unused_shown_name`,
  `dead_code`, `unreachable_switch_case`, etc. (resolved, exact).
- saropa_lints: `avoid_unused_parameters`, `avoid_unused_callback_parameters`, `avoid_unused_assignment`,
  `avoid_unused_instances`, `avoid_unused_generics`, `avoid_unnecessary_overrides`, `avoid_commented_out_code`,
  `prefer_no_commented_out_code`, `avoid_unreachable_for_loop`, plus the cross-file tools
  `crossFile.unusedFiles`, `unusedSymbols`, `deadImports` (`dart run saropa_lints:cross_file`).
- `scripts/dart_find_unused_methods.ps1` is a regex predecessor of the same idea.

Recommendation: the scanner does NOT detect unreferenced public declarations, unused files, params, enum values,
constant-condition branches or commented-out code. Users get those from the analyzer and saropa_lints. Reasons:
whole-program reachability needs entry points, library-vs-app mode, codegen/reflection/route-table/override
hazards; two tools already own that and a third would disagree with them.

## The one thing the scanner needs
A fix we apply can orphan a project-local helper: `_fmt(x)` replaced at every call site by a util call leaves
`_fmt` unreferenced. Neither tool reports it until after the fix, and the redundant-helpers wow feature
already knows which helper a replacement came from.

Design (narrow):
1. After planning a `replaceable` fix batch, collect per target file: helper name H (private or file-local
   top-level / member) and the set of call-site ranges the batch rewrites.
2. Count remaining references to H in the same library (file plus its `part` files; private names cannot be
   referenced elsewhere) by identifier tokens, excluding the declaration name and the rewritten ranges.
   Public helpers are skipped (cross-file reach is saropa_lints' `unusedSymbols` job).
3. Zero remaining references: emit a second finding `wow:orphaned-helper`, tier review, confidence 0.8, with a
   delete edit for the declaration (doc comment and metadata included). Never `safe`: the name may be used by
   reflection, tests or generated code.
4. Duplicate detector: nothing to wire. An orphaned helper is deleted, not centralised; after the fix is applied
   a re-scan no longer sees it.

Status: no code from the exploration is kept; the working prototype (general module) was discarded per scope
change. Implement the narrow step inside the fix planner when scheduled.
