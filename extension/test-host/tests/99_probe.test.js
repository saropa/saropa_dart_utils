const { vscode, ext } = require('./helpers');
describe('probe', () => { it('x', async () => {
  const r = await vscode.workspace.findFiles('**/pubspec.yaml', '**/node_modules/**', 1);
  const cmds = (await vscode.commands.getCommands(true)).filter((c) => /findings|saropaUtils.*focus/i.test(c));
  let focus; try { await vscode.commands.executeCommand('saropaUtils.findings.focus'); focus = 'ok'; } catch (e) { focus = String(e); }
  console.log('PROBE', JSON.stringify({ found: r.map(String), cmds, focus }));
  require('fs').writeFileSync(process.env.HOSTTEST_OUT + '.probe', JSON.stringify({ found: r.map(String), cmds, focus }));
}); });
