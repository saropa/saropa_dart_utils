/** Extension entry point: intentionally thin. Real wiring lives in extension-activation.ts. */
import * as vscode from 'vscode';
import { ScannerApi } from './api/api-types';
import { disposeActivation, runActivation } from './extension-activation';
import { ScannerClient } from './core/types';

export function activate(ctx: vscode.ExtensionContext, clientOverride?: ScannerClient): ScannerApi {
  const output = vscode.window.createOutputChannel('Saropa Scanner');
  ctx.subscriptions.push(output);
  return runActivation(ctx, output, clientOverride);
}

export function deactivate(): void { disposeActivation(); }
