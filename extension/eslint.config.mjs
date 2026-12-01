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
    },
  },
  { files: ['src/test/**/*.ts'], rules: { 'max-lines': 'off' } },
);
