/** Scanner settings model: read from any getter (vscode config or a test stub), validate and clamp. Pure. */
import { FixComment, FixCommitPer, LowPriorityMode } from './types';
import { validateGlob } from '../exclude/exclude-glob';
import { isSafeGitRef } from './cli';

export const SETTINGS_PREFIX = 'saropaUtils';
/** Pre-0.2 prefix (the extension was "Saropa Dart Scanner"); read as a fallback so existing settings keep working. */
export const LEGACY_SETTINGS_PREFIX = 'saropaScanner';

export const DEFAULT_EXCLUDE = ['**/build/**', '**/.dart_tool/**', '**/*.g.dart'];
export const DEFAULT_LOW_PRIORITY_GLOBS = ['**/test/**', '**/integration_test/**', '**/*_test.dart', '**/example/**', '**/benchmark/**', '**/tool/**'];

export interface ScannerSettings {
  minConfidence: number;
  safetyLevel: 'safe' | 'review';
  lowPriorityMode: LowPriorityMode;
  lowPriorityGlobs: string[];
  jobs: number;
  scanOnSave: boolean;
  scanOnSaveDebounceMs: number;
  maxFiles: number;
  maxFindings: number;
  minFreeMemoryMb: number;
  changedSince: string;
  dupesComplexityWeight: boolean;
  fixComment: FixComment;
  fixGit: boolean;
  fixCommitPer: FixCommitPer;
  /** Low priority, auto jobs and waiting on the CLI lock (default on; matters when Saropa Lints shares the machine). */
  politeMode: boolean;
  /** Also run the whole-project repeated-code analysis after a save-triggered scan (off: it costs a full scan). */
  scanOnSaveIncludeRepeated: boolean;
}

export const DEFAULTS: ScannerSettings = {
  minConfidence: 0.7, safetyLevel: 'safe', lowPriorityMode: 'low', lowPriorityGlobs: DEFAULT_LOW_PRIORITY_GLOBS,
  jobs: 0, scanOnSave: true, scanOnSaveDebounceMs: 800, maxFiles: 20000, maxFindings: 5000,
  minFreeMemoryMb: 256, changedSince: '',
  dupesComplexityWeight: true, fixComment: 'brief', fixGit: false, fixCommitPer: 'run',
  politeMode: true, scanOnSaveIncludeRepeated: false,
};

/**
 * Settings whose values become CLI arguments or choose what runs. They are `scope: machine` in package.json (a repository's
 * .vscode/settings.json cannot set them) and are read from user settings only, including the legacy `saropaScanner.*` keys.
 */
export const MACHINE_ONLY_KEYS: readonly string[] = ['command', 'scannerPath', 'cli.path', 'changedSince', 'fix.git', 'fix.commitPer', 'fix.comment'];

/** Config keys (relative to the `saropaUtils` section) for each settings field. */
export const KEYS: Record<keyof ScannerSettings, string> = {
  minConfidence: 'minConfidence', safetyLevel: 'safetyLevel', lowPriorityMode: 'lowPriority.mode',
  lowPriorityGlobs: 'lowPriority.globs', jobs: 'jobs', scanOnSave: 'scanOnSave',
  scanOnSaveDebounceMs: 'scanOnSaveDebounceMs', maxFiles: 'maxFiles', maxFindings: 'maxFindings',
  minFreeMemoryMb: 'minFreeMemoryMb', changedSince: 'changedSince',
  dupesComplexityWeight: 'dupes.complexityWeight', fixComment: 'fix.comment', fixGit: 'fix.git', fixCommitPer: 'fix.commitPer',
  politeMode: 'politeMode', scanOnSaveIncludeRepeated: 'scanOnSave.includeRepeatedCode',
};

const clamp = (v: unknown, lo: number, hi: number, d: number): number =>
  (typeof v === 'number' && Number.isFinite(v) ? Math.min(hi, Math.max(lo, v)) : d);

/** Coerce an untrusted partial object into valid settings; invalid fields fall back to the base value. */
export function sanitizeSettings(raw: Record<string, unknown>, base: ScannerSettings = DEFAULTS): ScannerSettings {
  const globs = Array.isArray(raw.lowPriorityGlobs)
    ? [...new Set(raw.lowPriorityGlobs.filter((g): g is string => typeof g === 'string').map((g) => g.trim()).filter((g) => validateGlob(g).ok))]
    : base.lowPriorityGlobs;
  const mode = raw.lowPriorityMode;
  return {
    minConfidence: clamp(raw.minConfidence, 0, 1, base.minConfidence),
    safetyLevel: raw.safetyLevel === 'review' ? 'review' : raw.safetyLevel === 'safe' ? 'safe' : base.safetyLevel,
    lowPriorityMode: mode === 'skip' || mode === 'low' || mode === 'normal' ? mode : base.lowPriorityMode,
    lowPriorityGlobs: globs,
    jobs: Math.floor(clamp(raw.jobs, 0, 64, base.jobs)),
    scanOnSave: typeof raw.scanOnSave === 'boolean' ? raw.scanOnSave : base.scanOnSave,
    scanOnSaveDebounceMs: Math.floor(clamp(raw.scanOnSaveDebounceMs, 100, 60000, base.scanOnSaveDebounceMs)),
    maxFiles: Math.floor(clamp(raw.maxFiles, 100, 500000, base.maxFiles)),
    maxFindings: Math.floor(clamp(raw.maxFindings, 100, 100000, base.maxFindings)),
    minFreeMemoryMb: Math.floor(clamp(raw.minFreeMemoryMb, 0, 65536, base.minFreeMemoryMb)),
    changedSince: typeof raw.changedSince === 'string' ? (isSafeGitRef(raw.changedSince.trim()) ? raw.changedSince.trim() : '') : base.changedSince,
    dupesComplexityWeight: typeof raw.dupesComplexityWeight === 'boolean' ? raw.dupesComplexityWeight : base.dupesComplexityWeight,
    fixComment: raw.fixComment === 'off' || raw.fixComment === 'brief' || raw.fixComment === 'full' ? raw.fixComment : base.fixComment,
    fixGit: typeof raw.fixGit === 'boolean' ? raw.fixGit : base.fixGit,
    politeMode: typeof raw.politeMode === 'boolean' ? raw.politeMode : base.politeMode,
    scanOnSaveIncludeRepeated: typeof raw.scanOnSaveIncludeRepeated === 'boolean' ? raw.scanOnSaveIncludeRepeated : base.scanOnSaveIncludeRepeated,
    fixCommitPer: raw.fixCommitPer === 'rule' || raw.fixCommitPer === 'cluster' || raw.fixCommitPer === 'run' ? raw.fixCommitPer : base.fixCommitPer,
  };
}

/** Read all settings through `get(key, default)`. */
export function readSettings(get: <T>(key: string, d: T) => T): ScannerSettings {
  const raw: Record<string, unknown> = {};
  for (const [field, key] of Object.entries(KEYS)) {
    raw[field] = get<unknown>(key, (DEFAULTS as unknown as Record<string, unknown>)[field]);
  }
  return sanitizeSettings(raw);
}
