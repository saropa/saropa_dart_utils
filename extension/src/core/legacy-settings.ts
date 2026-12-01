/** Fallback reads of the pre-0.2 `saropaScanner.*` settings (pure; the vscode side supplies `inspect` results). */

/** The scopes of `WorkspaceConfiguration.inspect()` that hold user-written values. */
export interface InspectLike<T> { globalValue?: T; workspaceValue?: T; workspaceFolderValue?: T }

/** The most specific user-written value, or undefined when the key was never set. */
export function explicitValue<T>(i: InspectLike<T> | undefined): T | undefined {
  if (!i) { return undefined; }
  return i.workspaceFolderValue ?? i.workspaceValue ?? i.globalValue;
}

/**
 * New key wins when the user wrote it; otherwise a value written under the old key is honoured;
 * otherwise `fallback` (the contributed default, as `get` resolved it).
 */
export function readWithLegacy<T>(current: InspectLike<T> | undefined, legacy: InspectLike<T> | undefined, fallback: T): T {
  return explicitValue(current) ?? explicitValue(legacy) ?? fallback;
}

/** For machine-only keys: only the user-level (global) value counts, so a workspace file cannot smuggle a value in via either prefix. */
export const userLevelOnly = <T>(i: InspectLike<T> | undefined): InspectLike<T> => ({ globalValue: i?.globalValue });
