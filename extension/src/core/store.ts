/** Pure finding store keyed by workspace-relative file. */
import { Finding } from './types';

/** Pure finding store keyed by workspace-relative file; supports per-file replacement. */
export class FindingStore {
  private byFile = new Map<string, Finding[]>();
  setAll(fs: Finding[]): void {
    this.byFile.clear();
    for (const f of fs) {this.add(f);}
  }
  replaceFile(file: string, fs: Finding[]): void {
    this.byFile.delete(file);
    for (const f of fs) {this.add(f);}
  }
  private add(f: Finding): void {
    const a = this.byFile.get(f.file);
    if (a) {a.push(f);} else {this.byFile.set(f.file, [f]);}
  }
  files(): string[] { return [...this.byFile.keys()]; }
  forFile(file: string): Finding[] { return this.byFile.get(file) ?? []; }
  all(): Finding[] { return [...this.byFile.values()].flat(); }
  count(): number { return this.all().length; }
}
