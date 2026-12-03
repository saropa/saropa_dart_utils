"""Find the real line comments in Dart source.

Counting quotes on one line cannot tell a comment from string content, so this
tracks strings (including triple-quoted and interpolated ones) and block
comments across the whole file.
"""

import re

# Tokens that matter in code. "r" starts a raw string only when it is not the
# tail of an identifier.
CODE = re.compile(
    r"(?P<line>//[^\n]*)|(?P<block>/\*)|(?P<open>\{)|(?P<close>\})"
    r"""|(?P<text>(?:(?<![\w$])r)?(?:'''|\"\"\"|'|"))"""
)
# Dart block comments nest.
BLOCK = re.compile(r"(?P<block>/\*)|(?P<end>\*/)")


def _string_pattern(opener: str) -> re.Pattern:
    """Tokens that matter inside the string started by opener."""
    quote = opener.lstrip("r")
    parts = [f"(?P<end>{quote})"]
    # Raw strings have neither escapes nor interpolation.
    if not opener.startswith("r"):
        parts = [r"(?P<escape>\\[\s\S])", r"(?P<interpolate>\$\{)", *parts]
    # A one-line string cannot cross a line; ending it there stops one
    # malformed line from hiding every comment below it.
    if len(quote) == 1:
        parts.append(r"(?P<unterminated>\n)")
    return re.compile("|".join(parts))


def _step(stack: list, kind: str, token: str) -> None:
    """Update the nesting stack for one token."""
    if kind in ("end", "unterminated"):
        stack.pop()
    elif kind == "block":
        stack.append(BLOCK)
    elif kind == "text":
        stack.append(_string_pattern(token))
    # Braces are counted so the "}" closing an interpolation is recognized.
    elif kind in ("open", "interpolate"):
        stack.append(CODE)
    elif kind == "close" and len(stack) > 1:
        stack.pop()


def comment_columns(content: str) -> dict[int, int]:
    """Map 0-based line index to the column where its line comment starts."""
    stack, pos, found = [CODE], 0, {}
    while match := stack[-1].search(content, pos):
        kind, pos = match.lastgroup, match.end()
        if kind != "line":
            _step(stack, kind, match[0])
            continue
        start = match.start()
        index = content.count("\n", 0, start)
        found[index] = start - content.rfind("\n", 0, start) - 1
    return found
