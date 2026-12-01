/** Client-side helpers prepended to every webview script (a string, run inside the webview). */
export const COMMON_JS = `
const vscode = acquireVsCodeApi();
const send = (type, payload) => vscode.postMessage(Object.assign({ type }, payload || {}));
/** Create an element; text is always assigned via textContent so scanned content cannot inject markup. */
function el(tag, props, kids) {
  const e = document.createElement(tag);
  for (const k of Object.keys(props || {})) {
    if (k === 'text') { e.textContent = props[k]; }
    else if (k === 'class') { e.className = props[k]; }
    else if (k === 'style') { e.style.cssText = props[k]; }
    else if (k.startsWith('on')) { e.addEventListener(k.slice(2), props[k]); }
    else { e.setAttribute(k, props[k]); }
  }
  for (const c of [].concat(kids || [])) { if (c) { e.append(c); } }
  return e;
}
const $ = (id) => document.getElementById(id);
function clear(node) { while (node.firstChild) { node.removeChild(node.firstChild); } }
`;
