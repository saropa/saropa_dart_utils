/** Output of a real scanner process whose multi-byte characters arrive split between two chunks. */
import { describe, expect, it } from 'vitest';
import { spawnScanner } from '../core/scanner-spawn';
import { ProgressEvent } from '../progress/progress-events';

/** A node script that writes `text` to a stream in two parts, cut after `at` bytes, with a pause so they arrive apart. */
const split = (stream: 'stdout' | 'stderr', text: string, at: number): string =>
  `{ const b = Buffer.from(${JSON.stringify(text)}, 'utf8'); process.${stream}.write(b.subarray(0, ${at})); setTimeout(() => process.${stream}.write(b.subarray(${at})), 200); }`;

const token = { cancelled: false, onCancel: () => undefined };

describe('scanner output split inside a character', () => {
  it('keeps the character on stdout, stderr and in a progress line', async () => {
    const progress = '{"event":"progress","phase":"scan","done":1,"total":2,"file":"é.dart"}\n';
    const script = [
      // Cut after the first of the four bytes of the emoji, and after the first of the two bytes of the accent.
      split('stdout', '\u{1F600} done', 1),
      split('stderr', `${progress}café\n`, Buffer.from(progress.slice(0, progress.indexOf('é'))).length + 1),
    ].join('\n');
    const events: ProgressEvent[] = [];
    const out = await spawnScanner(new Set(), { exe: process.execPath, args: ['-e', script], cwd: process.cwd() }, { token, onProgress: (e) => events.push(e) });
    expect(out.stdout).toBe('\u{1F600} done');
    expect(out.stderr).toBe('café\n');
    expect(events).toMatchObject([{ file: 'é.dart' }]);
  }, 30_000);
});
