"""Turn one card and its captured outputs into a standalone HTML page."""

import html
import re

# Shown in the card header and in the import line of every card.
PACKAGE = "saropa_dart_utils"
WIDTH = 960  # CSS pixels; every card shares it so they line up on a web page.

# Order matters: comments and strings must win over keywords inside them.
TOKEN_RE = re.compile(
    r"(?P<com>//[^\n]*)|(?P<str>'(?:\\.|[^'\\\n])*')|(?P<num>\b\d+(?:\.\d+)?\b)"
    r"|(?P<kw>\b(?:await|async|final|var|const|if|throw|return|true|false|null|import)\b)"
    r"|(?P<type>\b[A-Z][A-Za-z0-9_]*\b)|(?P<fn>\b[a-z_]\w*(?=\())")


def highlight(code):
    """Minimal Dart highlighter; avoids installing any third-party package."""
    parts, last = [], 0
    for m in TOKEN_RE.finditer(code):
        parts.append(html.escape(code[last:m.start()], quote=False))
        parts.append(f'<span class="{m.lastgroup}">{html.escape(m.group(), quote=False)}</span>')
        last = m.end()
    parts.append(html.escape(code[last:], quote=False))
    return "".join(parts)


def split_comment(code):
    """Split code into (expression, trailing comment) at the first real // comment.

    Why: str.partition(" //") also split at "//" inside a quoted string such as
    'a //b', which moved the semicolon into the string and corrupted the card.
    TOKEN_RE scans left to right and consumes quoted strings whole, so the first
    'com' match is a genuine comment. Only single-quoted strings are tokenized, which
    is the only quoting style the card snippets use.
    """
    for m in TOKEN_RE.finditer(code):
        if m.lastgroup == "com":
            # Keep the whitespace before the comment with the comment, as before.
            expr = code[:m.start()]
            stripped = expr.rstrip()
            return stripped, expr[len(stripped):] + code[m.start():]
    return code, ""


THEMES = {
    "light": {"page": "#eef0f6", "card": "#ffffff", "text": "#1f2330", "muted": "#5d6475",
              "line": "#dde1ea", "com": "#6a737d", "str": "#0a6b34", "num": "#9a4d00",
              "kw": "#a626a4", "type": "#005cc5", "fn": "#6f42c1", "outbg": "#f1f4fb",
              "out": "#1f2330", "accent": "#4b0082"},
    "dark": {"page": "#0d0f14", "card": "#171a22", "text": "#e6e8ef", "muted": "#9aa2b4",
             "line": "#2a2f3d", "com": "#8b93a7", "str": "#98c379", "num": "#e5a56b",
             "kw": "#d787e8", "type": "#6cb6ff", "fn": "#c3a6ff", "outbg": "#202532",
             "out": "#e6e8ef", "accent": "#b794f6"},
}


def render_html(card, outputs, theme):
    """Compose one card: header, import line, then each call with its real output."""
    # The theme is injected as CSS variables so one stylesheet serves light and dark.
    t = THEMES[theme]
    blocks = [f'<div class="code">{highlight(f"import {chr(39)}package:{PACKAGE}/{PACKAGE}.dart{chr(39)};")}</div>']
    values = iter(outputs)
    for kind, code in card["steps"]:
        # Semicolon goes before any trailing comment so the shown code stays valid Dart.
        if kind == "call":
            # split_comment ignores "//" inside quoted strings (partition did not).
            expr, comment = split_comment(code)
            shown = f"{expr};{comment}"
            blocks.append(f'<div class="step"><div class="code">{highlight(shown)}</div>'
                          f'<div class="out"><span class="arrow">→</span>'
                          f'<span>{html.escape(next(values), quote=False)}</span></div></div>')
        else:
            blocks.append(f'<div class="step"><div class="code">{highlight(code)}</div></div>')
    css_vars = "".join(f"--{k}:{v};" for k, v in t.items())
    return f"""<!doctype html><html><head><meta charset="utf-8"><style>
:root{{{css_vars}}}
*{{margin:0;padding:0;box-sizing:border-box}}
html,body{{width:{WIDTH}px;background:var(--page);overflow:hidden}}
#frame{{padding:24px;background:var(--page)}}
#card{{background:var(--card);border:1px solid var(--line);border-radius:16px;padding:28px 32px 30px}}
header{{display:flex;justify-content:space-between;align-items:baseline;font-family:'Segoe UI',sans-serif}}
h1{{font-size:34px;color:var(--accent);font-weight:700}}
.pkg{{font-family:'Cascadia Code',Consolas,monospace;font-size:16px;color:var(--muted)}}
.sub{{font-family:'Segoe UI',sans-serif;font-size:17px;color:var(--muted);margin:2px 0 16px;
      padding-bottom:16px;border-bottom:1px solid var(--line)}}
.code,.out{{font-family:'Cascadia Code',Consolas,'Segoe UI Emoji',monospace;font-size:16px;
      line-height:1.55;white-space:pre-wrap;overflow-wrap:anywhere;font-variant-ligatures:none;color:var(--text)}}
.step{{margin-top:14px}}
.out{{display:flex;gap:10px;background:var(--outbg);color:var(--out);border-left:3px solid var(--accent);
      border-radius:0 6px 6px 0;padding:3px 12px;margin-top:4px}}
.arrow{{color:var(--accent)}}
.com{{color:var(--com)}}.str{{color:var(--str)}}.num{{color:var(--num)}}
.kw{{color:var(--kw)}}.type{{color:var(--type)}}.fn{{color:var(--fn)}}
</style></head><body><div id="frame"><div id="card">
<header><h1>{card['title']}</h1><span class="pkg">{PACKAGE}</span></header>
<div class="sub">{card['subtitle']}</div>
{''.join(blocks)}
</div></div>
<script>
// Report height for cropping, and count code lines that wrapped (should be none).
const wrapped=[...document.querySelectorAll('.code,.out')].filter(e=>{{
  const lh=parseFloat(getComputedStyle(e).lineHeight);
  const pad=e.classList.contains('out')?6:0;
  const expected=e.classList.contains('out')?1:e.textContent.split('\\n').length;
  return Math.round((e.clientHeight-pad)/lh)>expected;}}).length;
document.body.dataset.h=Math.ceil(document.getElementById('frame').getBoundingClientRect().height);
document.body.dataset.wrapped=wrapped;
</script></body></html>"""
