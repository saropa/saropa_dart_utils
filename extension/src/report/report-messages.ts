/** Report screen message protocol and pure handler. Untrusted file paths are validated before opening. */
import { EXPORT_FORMATS, ExportFormat } from './report-export';
import { DEFAULT_FILTER, ReportFilter, ReportModel, SeverityFilter } from './report-model';

export type ReportIn =
  | { type: 'ready' } | { type: 'refresh' }
  | { type: 'filter'; filter: ReportFilter }
  | { type: 'open'; file: string; line: number; col: number }
  | { type: 'export'; format: ExportFormat };
export type ReportOut =
  | { type: 'report'; model: ReportModel }
  | { type: 'notice'; level: 'info' | 'warn' | 'error'; text: string };

export interface ReportDeps {
  model(filter: ReportFilter): Promise<ReportModel>;
  open(file: string, line: number, col: number): Promise<void>;
  export(format: ExportFormat, filter: ReportFilter): Promise<string>;
}

/** Workspace-relative paths only: reject absolute paths, drive letters, NULs and `..` segments. */
export function isSafeRelativePath(p: string): boolean {
  if (!p || p.length > 1024 || p.includes('\0')) { return false; }
  if (/^([a-zA-Z]:)?[\\/]/.test(p)) { return false; }
  return !p.split(/[\\/]/).includes('..');
}

const SEVERITIES: readonly string[] = ['all', 'info', 'warning'];

export function parseReportMessage(m: unknown): ReportIn | undefined {
  if (!m || typeof m !== 'object') { return undefined; }
  const o = m as Record<string, unknown>;
  switch (o.type) {
    case 'ready': case 'refresh': return { type: o.type };
    case 'filter': {
      const f = o.filter as Record<string, unknown> | undefined;
      if (!f || typeof f.severity !== 'string' || !SEVERITIES.includes(f.severity)) { return undefined; }
      return { type: 'filter', filter: { severity: f.severity as SeverityFilter, includeLowPriority: f.includeLowPriority !== false } };
    }
    case 'open':
      if (typeof o.file !== 'string' || !isSafeRelativePath(o.file)) { return undefined; }
      return { type: 'open', file: o.file, line: Math.max(1, Math.floor(Number(o.line) || 1)), col: Math.max(1, Math.floor(Number(o.col) || 1)) };
    case 'export':
      return typeof o.format === 'string' && EXPORT_FORMATS.includes(o.format) ? { type: 'export', format: o.format as ExportFormat } : undefined;
    default: return undefined;
  }
}

export class ReportController {
  private filter: ReportFilter = DEFAULT_FILTER;
  constructor(private readonly d: ReportDeps) {}

  async refresh(post: (m: ReportOut) => void): Promise<void> { post({ type: 'report', model: await this.d.model(this.filter) }); }

  async handle(raw: unknown, post: (m: ReportOut) => void): Promise<void> {
    const msg = parseReportMessage(raw);
    if (!msg) { post({ type: 'notice', level: 'error', text: 'Ignored malformed message.' }); return; }
    switch (msg.type) {
      case 'ready': case 'refresh': await this.refresh(post); return;
      case 'filter': this.filter = msg.filter; await this.refresh(post); return;
      case 'open': await this.d.open(msg.file, msg.line, msg.col); return;
      case 'export': {
        const where = await this.d.export(msg.format, this.filter);
        post({ type: 'notice', level: 'info', text: `Exported to ${where}` }); return;
      }
    }
  }
}
