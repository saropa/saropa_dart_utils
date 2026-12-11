# PROPOSAL: Show lint warnings and type errors live in the Problems panel

**Status: Done** (root lint task, ESLint settings and type-aware rules added; checked with `npm run lint`, not in the editor)

Filed: 2026-12-11, at the owner's request, from saropa_translate.

## Problem

The VS Code Problems panel stays empty while editing the Saropa Dart Utils extension code. The owner wants lint warnings and type errors to show there live, as they do in Flutter projects.

## Facts in this repo (checked 2026-12-11)

- `extension\eslint.config.mjs` exists, `package.json` has `"lint": "eslint src"`, and eslint, @eslint/js and typescript-eslint are installed in `extension\node_modules`.
- `.vscode\settings.json` has no `eslint.workingDirectories`.
- Unconfirmed: that this is why nothing shows when the repo root is the open folder. It was not tested in the editor.
- The existing config has no type-aware rules (no `no-floating-promises` or `no-misused-promises`).

## Steps

1. In `.vscode/settings.json` at the repo root set `eslint.workingDirectories` to the `extension` folder (see below).
2. Reload the VS Code window, open a file under `extension\src` and check the Problems panel. If it is still empty, read the ESLint channel in the Output panel for the reason.
3. Optional: add the type-aware parts of the reference config (`projectService` and its rules) to the existing config, keeping its house-style rules. No new packages are needed.

Installing packages needs the owner's approval first. Do not mass-fix the findings or disable rules to get a clean run; report the counts per rule.

Already done on this PC, for all projects: the VS Code user setting `typescript.tsserver.experimental.enableProjectDiagnostics` is `true`, so type errors show for every file of a TypeScript project, not only open files. The ESLint extension (`dbaeumer.vscode-eslint`) is installed.

## Reference config

From `d:\src\saropa_translate\extension\eslint.config.mjs`. Adjust `ignores` and the test folder glob to this repo.

```js
// ESLint flat config for the extension's TypeScript. It exists so that problems show live in the
// VS Code Problems panel (through the ESLint extension) and with `npm run lint`.
// The compiler (tsconfig.json) already reports type errors; these rules cover what it accepts.
import js from '@eslint/js';
import tseslint from 'typescript-eslint';

export default tseslint.config(
  // Only TypeScript sources are linted: out/ is compiler output, tool/ is a temporary copy made
  // while packaging, and the few plain JS files have no type information for these rules.
  { ignores: ['out/**', 'tool/**', 'node_modules/**', '**/*.{js,cjs,mjs}'] },
  js.configs.recommended,
  // The non-type-checked preset: the type-checked preset adds the no-unsafe-* family, which
  // floods on parsed JSON and webview messages. The type-aware rules wanted are listed below.
  ...tseslint.configs.recommended,
  {
    files: ['**/*.ts'],
    languageOptions: {
      parserOptions: {
        // Type-aware rules need the type checker; projectService uses the nearest tsconfig.json,
        // the same one the editor uses.
        projectService: true,
        // Resolve it from this folder, so linting also works when the repo root is the open folder.
        tsconfigRootDir: import.meta.dirname,
      },
    },
    rules: {
      // A promise nobody awaits loses its error, and the user's click then does nothing visible.
      '@typescript-eslint/no-floating-promises': 'warn',
      // An async function where a plain callback or a boolean is expected: rejections go
      // unhandled, and `if (promise)` is always true.
      '@typescript-eslint/no-misused-promises': 'warn',
      // `await` on something that is not a promise usually means the wrong function was called.
      '@typescript-eslint/await-thenable': 'warn',
      // An object turned into text shows "[object Object]" to the user.
      '@typescript-eslint/no-base-to-string': 'warn',
      // Dead names hide mistakes. A leading underscore marks one that is unused on purpose.
      '@typescript-eslint/no-unused-vars': [
        'warn',
        { argsIgnorePattern: '^_', varsIgnorePattern: '^_', caughtErrorsIgnorePattern: '^_' },
      ],
    },
  },
  // node:test's test() and describe() return promises that the runner itself awaits.
  { files: ['test/**/*.ts'], rules: { '@typescript-eslint/no-floating-promises': 'off' } },
);
```

With it go `"lint": "eslint src"` in package.json and, when the extension is not at the repo root, this in `.vscode/settings.json`:

```jsonc
"eslint.workingDirectories": [{ "directory": "extension", "changeProcessCWD": true }],
"eslint.validate": ["typescript"]
```
