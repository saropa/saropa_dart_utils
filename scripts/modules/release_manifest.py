"""Release write manifest: the single source of truth for what the auto-commit stages.

Each release step that writes a file registers its repo-relative path here right
after writing. The commit step (workflow.git_commit_and_push) stages only the
registered paths, plus formatter-changed `.dart` files it discovers via git.
WHY a manifest instead of a hard-coded list: the list in workflow.py had to be
kept in step with every writer by hand, and a forgotten writer (the
CHANGELOG_HISTORY.md sweep) was silently left out of the release commit. Now a
writer cannot write without naming the file in the same place.
"""

# Insertion-ordered, de-duplicated set (dict keys) of repo-relative POSIX paths.
_PATHS: dict[str, None] = {}


def register(*paths: str) -> None:
    """Record paths the current release step writes (repeat registration is harmless)."""
    for path in paths:
        # Normalize separators so the same file never appears twice on Windows.
        _PATHS[path.replace("\\", "/")] = None


def registered() -> list[str]:
    """Return the registered paths in registration order."""
    return list(_PATHS)


def clear() -> None:
    """Forget all registrations (a fresh run, and test isolation)."""
    _PATHS.clear()
