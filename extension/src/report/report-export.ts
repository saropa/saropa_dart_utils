/** Report export builders (json / md / csv). Pure string output. */
import { ReportModel } from './report-model';

export type ExportFormat = 'json' | 'md' | 'csv';
export const EXPORT_FORMATS: readonly string[] = ['json', 'md', 'csv'];

const csvCell = (s: string | number | boolean): string => {
  const t = String(s);
  // Prefix formula triggers so spreadsheets do not execute scanned text.
  const safe = /^[=+\-@]/.test(t) ? `'${t}` : t;
  return /[",\n\r]/.test(safe) ? `"${safe.replace(/"/g, '""')}"` : safe;
};

export function exportReport(format: ExportFormat, m: ReportModel): string {
  if (format === 'json') { return JSON.stringify(m, null, 2); }
  if (format === 'csv') {
    const head = 'ruleId,file,line,col,severity,kind,lowPriority,message';
    return [head, ...m.rows.map((r) => [r.ruleId, r.file, r.line, r.col, r.severity, r.kind, r.low, r.message].map(csvCell).join(','))].join('\n') + '\n';
  }
  const s = m.summary;
  const lines = ['# Saropa Utils report', '',
    `**${s.opportunities} opportunities to use saropa_dart_utils** and ${s.clusters} repeated-code cluster(s)`,
    ...(m.meta?.versionLine ? ['', m.meta.versionLine] : []), ...(m.meta?.cliLine ? [m.meta.cliLine] : []), '',
    `- Findings: ${s.total} in ${s.files} file(s); ${s.fixable} fixable; ${s.lowPriority} low-priority; ${s.clusters} duplicate cluster(s)`, '',
    '## By util', ...m.byUtil.map((g) => `- ${g.key}: ${g.count}`), '',
    '## By rule', ...m.byRule.map((g) => `- ${g.key}: ${g.count}`), '',
    '## By folder', ...m.byFolder.map((g) => `- ${g.key}: ${g.count}`), '',
    '## Repeated code', ...m.clusters.map((c) => `- ${c.count}x ${c.suggestedUtil}${c.importUri ? ` (${c.importUri})` : ''}`), ''];
  return lines.join('\n');
}
