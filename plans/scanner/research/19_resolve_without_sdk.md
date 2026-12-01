# 19 Resolving receiver types without a Dart SDK

Problem: the `needsResolve` type check uses the analyzer, which reads the SDK sources (`<sdk>/lib/**`, `_internal/sdk_library_metadata`). A JIT run (`dart run`) finds the SDK by itself. The AOT executable cannot: before this change it only tried `dart` on PATH and assumed `<bin>/..` is the SDK, which is wrong for Flutter's `bin/dart` shim and fails entirely on VS Code machines without a Dart on PATH.

## Decision

1. Better discovery, in order: `DART_SDK`; `dart` on PATH (symlinks resolved, plus the Flutter shim mapping `bin/dart` to `bin/cache/dart-sdk`); `FLUTTER_ROOT`; `flutter` on PATH (`cache/dart-sdk`); an SDK next to the executable (`dart-sdk/`). Each candidate must contain `lib/_internal/sdk_library_metadata/lib/libraries.dart`.
2. No SDK found (AOT only): do not fail and do not bundle anything. Print one warning ("No Dart SDK found ... using syntactic type hints") and use `lib/src/resolve/syntactic_types.dart`.
3. Syntactic proofs (analyzer `parseString`, which needs no SDK and no package config): literals, `.toString()/.toList()/.toSet()/.split()/.trim()...`, `DateTime.now()`, `List.of/filled`, `as T`, and the declared type of the receiver identifier (parameter, local with a type or literal initialiser, field, top-level variable, for-each variable). A `false` verdict is only given between core types whose hierarchy is known (String vs List); user classes and generics are "unknown".
4. The same fallback also runs when real resolution answered "unknown" (unresolved package types, dynamic), so a project without `pub get` gets the cheap proof for declared types.

## Alternatives considered

* Bundling the SDK (~200 MB) or its `lib/` (~30 MB compressed): too heavy for the extension download; rejected.
* analyzer SDK summaries (`sdk.sum`): analyzer 7 no longer resolves from summaries (the `.sum` mechanism was removed); rejected. A downloadable SDK is a possible later option behind explicit consent (the extension already has a consented download path), not needed now.
* Running a `dart` subprocess helper: still needs a Dart.

## Limits

Syntactic proof covers declared and literal types only; chained calls, inferred `var x = foo()` and package types stay unresolved (finding keeps its low confidence, fix demoted to `review`, footer counts the hidden ones). Test hook: `SAROPA_SCAN_NO_SDK=1` forces the fallback.
