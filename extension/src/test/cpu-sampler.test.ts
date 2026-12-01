import { describe, expect, it } from 'vitest';
import { CpuInfoLike, CpuSampler, cpuUsageBetween, effectiveLoad } from '../cli/cpu-sampler';

const cpu = (busy: number, idle: number): CpuInfoLike[] => [{ times: { user: busy, nice: 0, sys: 0, idle, irq: 0 } }];

describe('cpu sampler', () => {
  it('computes usage from deltas', () => {
    expect(cpuUsageBetween(cpu(0, 0), cpu(75, 25))).toBe(0.75);
    expect(cpuUsageBetween(cpu(5, 5), cpu(5, 5))).toBe(0);
  });
  it('samples over 500ms, caches for 5s and shares in-flight samples', async () => {
    let t = 0; let reads = 0; let fire: (() => void) | undefined; let delay = 0;
    const snaps = [cpu(0, 0), cpu(50, 50)];
    const s = new CpuSampler({ cpus: () => snaps[Math.min(reads++, 1)], now: () => t, setTimer: (fn, ms) => { fire = fn; delay = ms; return 0; } });
    const a = s.sample(); const b = s.sample();
    expect(delay).toBe(500);
    t = 500; fire?.();
    expect(await a).toBe(0.5); expect(await b).toBe(0.5);
    t = 3000; expect(s.cached()).toBe(0.5); expect(reads).toBe(2);
    t = 6000; s.cached(); expect(reads).toBe(3);
  });
  it('effectiveLoad uses the sampler only on win32', () => {
    const sampler = { cached: () => 0.5 };
    expect(effectiveLoad('win32', 0, 8, sampler)).toBe(4);
    expect(effectiveLoad('linux', 3, 8, sampler)).toBe(3);
  });
});
