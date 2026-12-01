/** Cheap CPU-usage sampler for Windows, where `os.loadavg()` is always 0 (pure: the CPU reader and timer are injected). */

export interface CpuTimes { user: number; nice: number; sys: number; idle: number; irq: number }
export interface CpuInfoLike { times: CpuTimes }

const totals = (cpus: CpuInfoLike[]): { busy: number; total: number } => {
  let busy = 0; let total = 0;
  for (const c of cpus) {
    const t = c.times;
    const all = t.user + t.nice + t.sys + t.idle + t.irq;
    total += all; busy += all - t.idle;
  }
  return { busy, total };
};

/** Fraction (0..1) of non-idle CPU time between two `os.cpus()` snapshots; 0 when no time elapsed. */
export function cpuUsageBetween(a: CpuInfoLike[], b: CpuInfoLike[]): number {
  const x = totals(a); const y = totals(b);
  const dt = y.total - x.total;
  return dt <= 0 ? 0 : Math.min(1, Math.max(0, (y.busy - x.busy) / dt));
}

export interface SamplerDeps {
  cpus(): CpuInfoLike[];
  now(): number;
  setTimer(fn: () => void, ms: number): unknown;
}

/** Window between the two snapshots. */
export const SAMPLE_MS = 500;
/** A sample is reused for this long, so the busy check stays cheap on a burst of saves. */
export const CACHE_MS = 5000;

export class CpuSampler {
  private value = 0;
  private at = Number.NEGATIVE_INFINITY;
  private inFlight: Promise<number> | undefined;
  constructor(private readonly d: SamplerDeps) {}

  /** Usage 0..1 over a 500 ms window, cached for 5 s; concurrent callers share one sample. */
  sample(): Promise<number> {
    if (this.d.now() - this.at < CACHE_MS) { return Promise.resolve(this.value); }
    if (this.inFlight) { return this.inFlight; }
    const first = this.d.cpus();
    this.inFlight = new Promise<number>((resolve) => {
      this.d.setTimer(() => {
        this.value = cpuUsageBetween(first, this.d.cpus());
        this.at = this.d.now();
        this.inFlight = undefined;
        resolve(this.value);
      }, SAMPLE_MS);
    });
    return this.inFlight;
  }

  /** Last known usage (synchronous, for the save gate); starts a refresh when stale. 0 until the first sample completes. */
  cached(): number {
    if (this.d.now() - this.at >= CACHE_MS) { void this.sample(); }
    return this.value;
  }
}

/** Load figure comparable to a POSIX 1-minute load average: the real one off Windows, usage * cores on Windows. */
export function effectiveLoad(platform: string, loadavg1: number, cores: number, sampler: Pick<CpuSampler, 'cached'>): number {
  return platform === 'win32' ? sampler.cached() * cores : loadavg1;
}
