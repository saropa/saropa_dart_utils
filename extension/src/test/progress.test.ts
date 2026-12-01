import { describe, expect, it } from 'vitest';
import { ProgressLineBuffer, ProgressEvent, parseProgressLine } from '../progress/progress-events';
import { beginState, describeProgress, formatDuration, percent, progressIncrement, reduceProgress } from '../progress/progress-state';

describe('parseProgressLine', () => {
  it('parses start/progress/done/error', () => {
    expect(parseProgressLine('{"event":"start","phases":["discover","scan"],"files":10}'))
      .toEqual({ event: 'start', phases: ['discover', 'scan'], files: 10 });
    const p = parseProgressLine('{"event":"progress","phase":"scan","done":120,"total":4000,"file":"lib/a.dart","elapsedMs":900,"etaMs":2500,"cached":80}');
    expect(p).toEqual({ event: 'progress', phase: 'scan', done: 120, total: 4000, file: 'lib/a.dart', elapsedMs: 900, etaMs: 2500, cached: 80 });
    expect(parseProgressLine('{"event":"done","summary":{"total":3},"elapsedMs":10}')).toEqual({ event: 'done', summary: { total: 3 }, elapsedMs: 10 });
    expect(parseProgressLine('{"event":"error","message":"boom"}')).toEqual({ event: 'error', message: 'boom' });
  });
  it('ignores noise, bad json, unknown events, bad numbers', () => {
    expect(parseProgressLine('Resolving dependencies...')).toBeUndefined();
    expect(parseProgressLine('{"event":"progress"')).toBeUndefined();
    expect(parseProgressLine('{"event":"wat"}')).toBeUndefined();
    expect(parseProgressLine('{"event":"progress"}')).toBeUndefined();
    const p = parseProgressLine('{"event":"progress","phase":"scan","done":-5,"total":"x"}');
    expect(p).toMatchObject({ done: 0, total: 0 });
  });
  it('tolerates a missing optional summary and message', () => {
    expect(parseProgressLine('{"event":"done"}')).toEqual({ event: 'done', summary: {}, elapsedMs: undefined });
    expect(parseProgressLine('{"event":"error"}')).toEqual({ event: 'error', message: 'unknown error' });
  });
});

describe('ProgressLineBuffer', () => {
  it('reassembles lines split across chunks and forwards noise', () => {
    const ev: ProgressEvent[] = []; const noise: string[] = [];
    const b = new ProgressLineBuffer((e) => ev.push(e), (l) => noise.push(l));
    b.push('warn: slow\n{"event":"progress","phase":"sc');
    b.push('an","done":1,"total":2}\r\n{"event":"error","message":"x"}');
    expect(ev).toHaveLength(1);
    b.end();
    expect(ev).toHaveLength(2);
    expect(noise).toEqual(['warn: slow']);
  });
});

describe('progress state', () => {
  it('reduces a full run', () => {
    let s = beginState('scan');
    s = reduceProgress(s, { event: 'start', phases: ['discover', 'scan'], files: 100 });
    expect(s).toMatchObject({ phase: 'discover', total: 100, running: true });
    s = reduceProgress(s, { event: 'progress', phase: 'scan', done: 25, total: 100, file: 'a.dart', etaMs: 3000, cached: 5 });
    expect(percent(s)).toBe(25);
    expect(describeProgress(s)).toBe('scan 25/100 (25%) - ETA 3s');
    s = reduceProgress(s, { event: 'done', summary: { total: 1 }, elapsedMs: 4000 });
    expect(s).toMatchObject({ running: false, done: 100, phase: 'done' });
  });
  it('records errors and handles unknown totals', () => {
    const s = reduceProgress(beginState('fix'), { event: 'error', message: 'bad' });
    expect(s).toMatchObject({ running: false, error: 'bad' });
    expect(percent({ done: 3, total: 0 })).toBeUndefined();
    expect(progressIncrement(10, { done: 25, total: 100 })).toBe(15);
    expect(progressIncrement(30, { done: 25, total: 100 })).toBe(0);
  });
  it('formats durations', () => {
    expect(formatDuration(undefined)).toBe('--');
    expect(formatDuration(45_000)).toBe('45s');
    expect(formatDuration(125_000)).toBe('2m 5s');
    expect(formatDuration(3_725_000)).toBe('1h 2m');
  });
});
