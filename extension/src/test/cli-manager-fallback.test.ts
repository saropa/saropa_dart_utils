/** "Set Up Scanner" ending on the `dart run` fallback: consent, time limit, cancel and trust. */
import { beforeEach, describe, expect, it, vi } from 'vitest';
// First, so its mocks are registered ahead of the modules under test.
import { h, makeCtx, resetHarness } from './helpers/cli-manager-harness';
import { runBuild } from '../cli/cli-build';
import { CliManager } from '../cli/cli-manager';
import { FALLBACK_VERIFY_TIMEOUT_MS } from '../cli/cli-verify-fallback';

beforeEach(resetHarness);

describe('CliManager Set Up ending on the dart run fallback', () => {
  /** Setup whose build fails and whose download is declined, which lands on `dart run`. */
  async function setUp(log: string[] = []): Promise<void> {
    h.trusted = true;
    vi.mocked(runBuild).mockImplementationOnce(async () => ({ ok: false, reason: 'compile-failed', detail: 'boom' }));
    await new CliManager(makeCtx().ctx, (l) => log.push(l)).setup();
  }
  const consent = (): void => { h.info.mockImplementation(async (...a: unknown[]) => (a.includes('Run Check') ? 'Run Check' : undefined)); };
  const texts = (): string[] => h.info.mock.calls.map((c) => String(c[0]));
  const current = (): number => texts().filter((t) => t.startsWith('Saropa Utils: scanner: `dart run')).length;

  it('asks first, naming the command, and launches nothing when declined', async () => {
    h.info.mockImplementation(async () => undefined);
    await setUp();
    const ask = h.info.mock.calls.find((c) => c.includes('Run Check')) as [string, { modal: boolean; detail: string }];
    expect(ask[1].modal).toBe(true);
    expect(ask[1].detail).toContain('run saropa_scan:saropa_scan --version');
    expect(h.launch).not.toHaveBeenCalled();
    expect(texts()).toContain('Saropa Utils: the Dart fallback was not checked.');
    expect(current()).toBe(0);
  });
  it('names the fallback as current only after it answered', async () => {
    consent();
    await setUp();
    expect(h.launch.mock.calls[0]?.[1]).toEqual(['run', 'saropa_scan:saropa_scan', '--version']);
    expect(current()).toBe(1);
  });
  it('warns with the remedy when the fallback does not run', async () => {
    consent();
    h.launch.mockResolvedValue({ code: 65, output: 'Could not find package "saropa_scan"' });
    const log: string[] = [];
    await setUp(log);
    const last = h.warn.mock.calls.at(-1) as string[];
    expect(last[0]).toContain('saropaUtils.scannerPath');
    expect(last.slice(1)).toEqual(['Show Log', 'Copy Diagnostics']);
    expect(log.join('\n')).toContain('Could not find package');
    expect(current()).toBe(0);
  });
  for (const [name, end, expected] of [
    ['time limit', async () => { await vi.advanceTimersByTimeAsync(FALLBACK_VERIFY_TIMEOUT_MS); }, `no answer within ${FALLBACK_VERIFY_TIMEOUT_MS} ms`],
    ['cancel button', async () => { h.cancel?.(); }, 'the Dart fallback check was cancelled'],
  ] as const) {
    it(`ends a hanging check at the ${name}, and stops the launch`, async () => {
      vi.useFakeTimers();
      try {
        consent();
        let stopped: () => boolean = () => false;
        h.launch.mockImplementation((...a: unknown[]) => { stopped = a[4] as () => boolean; return new Promise(() => undefined); });
        const log: string[] = [];
        const done = setUp(log);
        await vi.advanceTimersByTimeAsync(0);
        expect(h.launch).toHaveBeenCalled();
        await end();
        await done;
        expect(stopped()).toBe(true);
        expect(log.join('\n')).toContain(expected);
        expect(current()).toBe(0);
      } finally { vi.useRealTimers(); }
    });
  }
  it('asks and launches nothing in an untrusted workspace, and warns once', async () => {
    h.info.mockImplementation(async () => undefined);
    await new CliManager(makeCtx({ 'saropaUtils.cli.downloadDeclined': true }).ctx, () => undefined).setup();
    expect(h.info).not.toHaveBeenCalled();
    expect(h.launch).not.toHaveBeenCalled();
    expect(h.warn).toHaveBeenCalledTimes(1);
  });
});
