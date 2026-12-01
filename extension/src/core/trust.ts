/** Workspace Trust gate (pure; the vscode side supplies `isTrusted`). Every process spawn goes through this. */
export const UNTRUSTED_MESSAGE =
  'Saropa Scanner is disabled in an untrusted workspace. Use "Manage Workspace Trust" to trust this folder and enable scanning.';

export class UntrustedWorkspaceError extends Error {
  constructor() { super(UNTRUSTED_MESSAGE); this.name = 'UntrustedWorkspaceError'; }
}

/** Throws unless trusted. `isTrusted` undefined means "no gate" (tests only). */
export function assertTrusted(isTrusted: (() => boolean) | undefined): void {
  if (isTrusted && !isTrusted()) { throw new UntrustedWorkspaceError(); }
}
