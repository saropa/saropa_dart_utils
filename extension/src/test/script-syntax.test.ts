import { describe, expect, it } from 'vitest';
import { configScript } from '../config-screen/config-script';
import { buildExecutionHtml } from '../execution/execution-html';
import { buildReportHtml } from '../report/report-html';

/** The client scripts are strings; make sure each at least parses as JavaScript. */
describe('webview client scripts parse', () => {
  const scriptOf = (html: string): string => /<script nonce="[^"]+">([\s\S]*)<\/script>/.exec(html)?.[1] ?? '';
  it.each([['config', configScript()], ['execution', scriptOf(buildExecutionHtml('n', 's'))], ['report', scriptOf(buildReportHtml('n', 's'))]])('%s', (_n, src) => {
    expect(src.length).toBeGreaterThan(100);
    expect(() => new Function(src)).not.toThrow();
  });
});
