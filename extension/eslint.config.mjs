import js from '@eslint/js';
import tseslint from 'typescript-eslint';

// House style (saropa-log-capture): small files, shallow nesting, strict equality, always braces.
export default tseslint.config(
  { ignores: ['out/**', 'dist/**', 'node_modules/**', 'esbuild.js', 'scripts/**'] },
  js.configs.recommended,
  ...tseslint.configs.recommended,
  {
    rules: {
      '@typescript-eslint/no-explicit-any': 'error',
      eqeqeq: 'error',
      curly: 'error',
      'max-lines': ['error', { max: 300, skipBlankLines: true, skipComments: true }],
      'max-params': ['error', 4],
      'max-depth': ['error', 3],
      // Off: nearly all of its reports are `String(value || "")` on fields of parsed JSON, which are
      // typed `unknown` but hold text, so the noise buries the other rules.
      '@typescript-eslint/no-base-to-string': 'off',
      // Off: it reports the initial values that are given to a variable before a try or a branch
      // assigns it. Those are deliberate safe defaults, not mistakes.
      'no-useless-assignment': 'off',
    },
  },
  {
    // Type-aware rules, limited to src/: files outside it are in no tsconfig, so asking for type
    // information there would turn an open file into a parse error.
    files: ['src/**/*.ts'],
    languageOptions: {
      parserOptions: {
        // tsconfig.test.json covers all of src/. projectService is not used because it reads only
        // tsconfig.json, which excludes src/test.
        project: './tsconfig.test.json',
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
    },
  },
  { files: ['src/test/**/*.ts'], rules: { 'max-lines': 'off' } },
);
