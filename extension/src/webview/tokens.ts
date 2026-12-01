/** Local design-token layer: the only place --vscode-* variables are referenced; screens use the aliases. */
export const TOKENS_CSS = `
:root{
  --surface-1:var(--vscode-editor-background);
  --surface-2:var(--vscode-sideBar-background, var(--vscode-editor-background));
  --fg:var(--vscode-foreground);
  --muted:var(--vscode-descriptionForeground);
  --border:var(--vscode-panel-border, var(--vscode-widget-border, transparent));
  --accent:var(--vscode-textLink-foreground);
  --warn:var(--vscode-editorWarning-foreground);
  --info:var(--vscode-editorInfo-foreground);
  --err:var(--vscode-errorForeground);
  --ok:var(--vscode-testing-iconPassed, var(--vscode-charts-green));
  --btn-bg:var(--vscode-button-background); --btn-fg:var(--vscode-button-foreground);
  --btn-hover:var(--vscode-button-hoverBackground);
  --btn2-bg:var(--vscode-button-secondaryBackground); --btn2-fg:var(--vscode-button-secondaryForeground);
  --input-bg:var(--vscode-input-background); --input-fg:var(--vscode-input-foreground);
  --input-border:var(--vscode-input-border, var(--border));
  --focus:var(--vscode-focusBorder);
  --s1:4px; --s2:8px; --s3:12px; --s4:16px;
  --font:var(--vscode-font-family); --mono:var(--vscode-editor-font-family);
}
*{box-sizing:border-box}
body{margin:0;padding:var(--s4);background:var(--surface-1);color:var(--fg);font-family:var(--font);font-size:var(--vscode-font-size)}
h1{font-size:1.4em;margin:0 0 var(--s3)} h2{font-size:1.1em;margin:var(--s4) 0 var(--s2)}
button{background:var(--btn-bg);color:var(--btn-fg);border:0;padding:var(--s1) var(--s3);cursor:pointer;border-radius:2px;font:inherit}
button:hover{background:var(--btn-hover)} button.secondary{background:var(--btn2-bg);color:var(--btn2-fg)}
button:disabled{opacity:.5;cursor:default}
input,select,textarea{background:var(--input-bg);color:var(--input-fg);border:1px solid var(--input-border);padding:var(--s1) var(--s2);font:inherit;border-radius:2px}
input:focus,select:focus,textarea:focus,button:focus-visible{outline:1px solid var(--focus)}
.card{background:var(--surface-2);border:1px solid var(--border);border-radius:4px;padding:var(--s3)}
.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(140px,1fr));gap:var(--s3)}
.card .n{font-size:1.8em;font-weight:600} .muted{color:var(--muted)} .err{color:var(--err)} .warn{color:var(--warn)} .ok{color:var(--ok)}
.row{display:flex;gap:var(--s2);align-items:center;flex-wrap:wrap;margin:var(--s2) 0}
table{border-collapse:collapse;width:100%} td,th{text-align:left;padding:var(--s1) var(--s2);border-bottom:1px solid var(--border)}
.link{color:var(--accent);cursor:pointer;background:none;padding:0;text-decoration:underline}
.bar{height:8px;background:var(--surface-2);border:1px solid var(--border);border-radius:4px;overflow:hidden}
.bar>div{height:100%;background:var(--accent);width:0}
code,.mono{font-family:var(--mono)}
`;
