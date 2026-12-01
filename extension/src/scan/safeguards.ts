/** Large-workspace safeguards: throttle, memory-pressure guard, caps. Pure helpers. */

/** Leading+trailing throttle: at most one call per `ms`, last call always delivered. */
export function throttle<A extends unknown[]>(fn: (...a: A) => void, ms: number): ((...a: A) => void) & { flush(): void; cancel(): void } {
  let last = 0; let timer: ReturnType<typeof setTimeout> | undefined; let pending: A | undefined;
  const fire = (): void => { timer = undefined; if (pending) { const a = pending; pending = undefined; last = Date.now(); fn(...a); } };
  const t = (...a: A): void => {
    pending = a;
    const wait = ms - (Date.now() - last);
    if (wait <= 0) { if (timer) { clearTimeout(timer); } fire(); } else if (!timer) { timer = setTimeout(fire, wait); }
  };
  t.flush = (): void => { if (timer) { clearTimeout(timer); } fire(); };
  t.cancel = (): void => { if (timer) { clearTimeout(timer); } timer = undefined; pending = undefined; };
  return t;
}

/** True when free memory is below the configured floor (skip background scans). 0 disables the guard. */
export function underMemoryPressure(freeBytes: number, minFreeMb: number): boolean {
  return minFreeMb > 0 && freeBytes < minFreeMb * 1024 * 1024;
}

export interface Capped<T> { items: T[]; total: number; truncated: boolean }

/** Cap a list, remembering the original size so the UI can say "showing N of M". */
export function capList<T>(items: T[], max: number): Capped<T> {
  return items.length > max ? { items: items.slice(0, max), total: items.length, truncated: true }
    : { items, total: items.length, truncated: false };
}
