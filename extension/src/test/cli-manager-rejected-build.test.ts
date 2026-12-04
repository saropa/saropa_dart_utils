/** A built binary that fails its launch check: discovery moves on, later windows skip it, "Set Up Scanner" checks it again. */
import { beforeEach, describe, expect, it, vi } from 'vitest';
// First, so its mocks are registered ahead of the modules under test.
import { h, makeCtx, resetHarness } from './helpers/cli-manager-harness';
import { runBuild } from '../cli/cli-build';
import { BUILD_REJECTED_KEY } from '../cli/cli-discovery-deps';
import { CliManager } from '../cli/cli-manager';

beforeEach(() => { resetHarness(); h.trusted = true; });

const exe = (): string => `/store/cli/built-${h.hash}/saropa_scan`;
const decline = { 'saropaUtils.cli.downloadDeclined': true };
/** The launch of the binary fails once; later launches succeed again. */
const failOnce = (): void => { h.launch.mockResolvedValueOnce({ code: 2, output: 'bad image' }); };
const manager = (state: Record<string, unknown>, log: string[] = []): CliManager => new CliManager(makeCtx(state).ctx, (l) => log.push(l));
/** A window opened after one whose build did not run, sharing its globalState and storage. */
async function afterFailedBuild(): Promise<Record<string, unknown>> {
  const { ctx, state } = makeCtx({ ...decline });
  failOnce();
  await new CliManager(ctx, () => undefined).resolve();
  h.launch.mockClear(); h.warn.mockClear(); h.info.mockClear();
  return state;
}

describe('CliManager built binary that does not run', () => {
  it('falls through to the Dart fallback and is remembered', async () => {
    failOnce();
    const { ctx, state } = makeCtx({ ...decline });
    const m = new CliManager(ctx, () => undefined);
    expect((await m.resolve()).source).toBe('dart-run');
    expect(state[BUILD_REJECTED_KEY]).toBe(exe());
    expect(m.setupProblemShown).toBe(true);
  });
  it('falls through to the download when that was not declined', async () => {
    failOnce();
    await manager({}).resolve();
    expect(h.download).toHaveBeenCalledTimes(1);
  });
  it('is neither used nor rebuilt in a later window, and the log says why', async () => {
    const state = await afterFailedBuild();
    vi.mocked(runBuild).mockClear();
    const log: string[] = [];
    expect((await manager(state, log).resolve()).source).toBe('dart-run');
    expect(runBuild).not.toHaveBeenCalled();
    expect(h.launch).not.toHaveBeenCalled();
    expect(log.join('\n')).toContain(`not using ${exe()}`);
  });
  it('is a new question once the bundled source changes', async () => {
    const state = await afterFailedBuild();
    h.hash = 'bbbbbbbbbbbbbbbb';
    expect((await manager(state).resolve()).source).toBe('built');
    expect(state[BUILD_REJECTED_KEY]).toBeUndefined();
  });
  it('is used again after Set Up Scanner sees it run, launched once', async () => {
    const state = await afterFailedBuild();
    const m = manager(state);
    await m.setup();
    expect(h.launch).toHaveBeenCalledTimes(1);
    expect(state[BUILD_REJECTED_KEY]).toBeUndefined();
    expect((await m.resolve()).source).toBe('built');
  });
  it('stays rejected when Set Up Scanner sees it fail again', async () => {
    const state = await afterFailedBuild();
    state['saropaUtils.cli.downloadDeclined'] = false;
    h.info.mockImplementation(async () => undefined);
    failOnce();
    const m = manager(state);
    await m.setup();
    expect(state[BUILD_REJECTED_KEY]).toBe(exe());
    expect((await m.resolve()).source).toBe('dart-run');
    expect(String(h.warn.mock.calls[0]?.[0])).toContain(`Delete the folder /store/cli/built-${h.hash}`);
  });
  it('is rebuilt by Set Up Scanner once its folder is gone', async () => {
    const state = await afterFailedBuild();
    h.built.clear();
    vi.mocked(runBuild).mockClear();
    await manager(state).setup();
    expect(runBuild).toHaveBeenCalledTimes(1);
    expect(state[BUILD_REJECTED_KEY]).toBeUndefined();
  });
});
