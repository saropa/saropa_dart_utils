/** Add/remove exclude globs: validates, updates the `saropaScanner.exclude` setting, mirrors into saropa_scan.yaml via the CLI. */
import { Token } from '../core/cancel-token';
import { ScannerClient } from '../core/types';
import { validateGlob } from './exclude-glob';

export interface ExcludeDeps {
  get(): string[];
  set(globs: string[]): Promise<void>;
  client: ScannerClient;
  root: () => string;
}

export interface ExcludeResult { ok: boolean; error?: string; warning?: string }

export class ExcludeService {
  constructor(private readonly d: ExcludeDeps) {}

  list(): string[] { return this.d.get(); }

  async add(raw: string): Promise<ExcludeResult> {
    const glob = raw.trim();
    const v = validateGlob(glob);
    if (!v.ok) { return { ok: false, error: v.error }; }
    const cur = this.d.get();
    if (cur.includes(glob)) { return { ok: false, error: 'Already excluded.' }; }
    await this.d.set([...cur, glob]);
    return this.mirror(() => this.d.client.excludeAdd(this.d.root(), glob, new Token()));
  }

  async remove(raw: string): Promise<ExcludeResult> {
    const glob = raw.trim();
    const cur = this.d.get();
    if (!cur.includes(glob)) { return { ok: false, error: 'Not in the exclude list.' }; }
    await this.d.set(cur.filter((g) => g !== glob));
    return this.mirror(() => this.d.client.excludeRemove(this.d.root(), glob, new Token()));
  }

  /** The CLI yaml edit is best-effort: the setting is the source of truth passed via --exclude. */
  private async mirror(fn: () => Promise<void>): Promise<ExcludeResult> {
    if (!this.d.root()) { return { ok: true }; }
    try { await fn(); return { ok: true }; } catch (e) {
      return { ok: true, warning: `Saved to settings; saropa_scan.yaml not updated (${e instanceof Error ? e.message : String(e)}).` };
    }
  }
}
