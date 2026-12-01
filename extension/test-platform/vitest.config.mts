import { defineConfig } from 'vitest/config';
// Run with: npx vitest run --config test-platform/vitest.config.mts
export default defineConfig({ test: { include: ['test-platform/**/*.test.ts'] } });
