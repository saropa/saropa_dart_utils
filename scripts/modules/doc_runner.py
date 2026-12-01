"""Delta-aware, live-progress `dart doc` runner (STEP 8 of publish.py).

Why: a blocking `dart doc` prints nothing until it finishes and always renders
the whole package. `dart doc` cannot render a subset, so the "delta" is a SKIP
decision: a fingerprint of every doc-relevant input (plus the Dart SDK version)
is stored after each successful run; when it still matches and the output
exists, regeneration is skipped.

Parallelism decision: `dart doc` is NOT overlapped with the test step. It only
needs lib source (not test results), so overlap is logically safe, but the Dart
toolchain on the release machine is CPU-bound (tests already use up to 4
workers); running dartdoc's analyzer pass alongside them thrashes the CPU and
slows both, and it would contend for the same pub/Flutter cache locks. So it
stays sequential, but it is still asynchronous: a reader thread streams
dartdoc's stdout while the main thread prints a live status line.

Output (`doc/api`) is gitignored (`**/doc/api/`), so a run never dirties the
tree. Docs are not required for publishing (pub.dev builds its own docs from
the uploaded source); this step is a local doc-validation gate only.
"""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import threading
import time
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

from . import platform as platform_mod
from . import test_runner
from . import ui

# Fingerprint lives under the already-gitignored .dart_tool/ so it never shows
# up as a dirty file and is wiped with `flutter clean` (forcing a fresh render).
FINGERPRINT_FILE = Path(".dart_tool") / "publish_docs_fingerprint.json"
OUTPUT_DIR = Path("doc") / "api"
# Single files whose content changes the rendered docs or how they are built.
INPUT_FILES = (
    "README.md", "CHANGELOG.md", "pubspec.yaml",
    "dartdoc_options.yaml", "analysis_options.yaml",
)
_LIBS_TOTAL = re.compile(r"Initialized dartdoc with (\d+) librar", re.I)
_LIB_DONE = re.compile(r"Generating docs for library (\S+)", re.I)
_DIAG = re.compile(r"\b(warning|error)\b", re.I)


def input_files(project_dir: Path) -> list[Path]:
    """All doc-relevant inputs: lib/**/*.dart, root config/docs, doc/ assets.

    doc/api is excluded: it is this step's own output, and hashing it would make
    every run invalidate the next.
    """
    found = sorted((project_dir / "lib").rglob("*.dart"))
    found += [project_dir / n for n in INPUT_FILES if (project_dir / n).is_file()]
    api = project_dir / OUTPUT_DIR
    doc = project_dir / "doc"
    if doc.is_dir():
        found += sorted(p for p in doc.rglob("*") if p.is_file() and api not in p.parents)
    return found


def compute_fingerprint(project_dir: Path, sdk_version: str) -> tuple[str, int]:
    """SHA-256 over (relative path, content) of every input plus the SDK version.

    Content (not mtime) is hashed so a checkout/format that rewrites timestamps
    without changing bytes does not force a pointless re-render. CRLF is
    normalized so autocrlf churn does not either. Returns (digest, input count).
    """
    digest = hashlib.sha256(sdk_version.encode("utf-8"))
    files = input_files(project_dir)
    for path in files:
        rel = path.relative_to(project_dir).as_posix()
        data = path.read_bytes().replace(b"\r\n", b"\n")
        digest.update(rel.encode("utf-8") + b"\0" + data + b"\0")
    return digest.hexdigest(), len(files)


def dart_sdk_version() -> str:
    """`dart --version` text; a new SDK renders differently, so it is an input."""
    res = subprocess.run(
        ["dart", "--version"], capture_output=True, text=True,
        shell=platform_mod.get_shell_mode(), encoding="utf-8", errors="replace",
    )
    return (res.stdout + res.stderr).strip()


def _stored_fingerprint(project_dir: Path) -> str | None:
    """Fingerprint saved by the last successful run, or None if absent/corrupt."""
    try:
        data = json.loads((project_dir / FINGERPRINT_FILE).read_text(encoding="utf-8"))
        return data.get("fingerprint")
    except (OSError, ValueError, AttributeError):
        return None  # Missing or unreadable cache simply means "regenerate".


def output_exists(project_dir: Path) -> bool:
    """True when doc/api holds a rendered index (a deleted output must re-render)."""
    return (project_dir / OUTPUT_DIR / "index.html").is_file()


def save_fingerprint(project_dir: Path, fingerprint: str) -> None:
    """Persist the fingerprint; callers invoke this ONLY after success + output."""
    path = project_dir / FINGERPRINT_FILE
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"fingerprint": fingerprint}), encoding="utf-8")


def is_up_to_date(project_dir: Path, fingerprint: str) -> bool:
    """Skip condition: stored fingerprint matches AND the output still exists."""
    return _stored_fingerprint(project_dir) == fingerprint and output_exists(project_dir)


@dataclass
class DocProgress:
    """State shared between the stdout reader thread and the status printer."""

    lock: threading.Lock = field(default_factory=threading.Lock)
    total: int = 0  # Library count when dartdoc reports it, else 0 (unknown).
    done: int = 0
    current: str = ""
    lines: list[str] = field(default_factory=list)  # Full raw output.
    start: float = field(default_factory=time.monotonic)


def feed_line(prog: DocProgress, line: str) -> None:
    """Fold one dartdoc stdout line into progress (totals, current library)."""
    with prog.lock:
        prog.lines.append(line)
        total = _LIBS_TOTAL.search(line)
        if total:
            prog.total = int(total.group(1))
        lib = _LIB_DONE.search(line)
        if lib:
            prog.done += 1
            prog.current = lib.group(1)


def render(prog: DocProgress) -> str:
    """Status line: done/total + percent when a total is known, else elapsed only."""
    with prog.lock:
        elapsed = test_runner.format_elapsed(time.monotonic() - prog.start)
        cur = prog.current[:50]
        if prog.total:
            pct = min(100, 100 * prog.done // prog.total)
            return f"  [{prog.done}/{prog.total} libraries {pct}%] {elapsed} | {cur}"
        return f"  [dart doc] {elapsed} | {cur or 'analyzing...'}"


def _read_stdout(proc: subprocess.Popen, prog: DocProgress) -> None:
    """Reader thread body: stream lines so the pipe never fills and blocks dartdoc."""
    for line in proc.stdout or []:
        feed_line(prog, line.rstrip("\r\n"))


def diagnostics(lines: list[str]) -> list[str]:
    """Lines mentioning warnings/errors, for the end-of-run report."""
    return [ln for ln in lines if _DIAG.search(ln) and ln.strip()]


def run_dart_doc(project_dir: Path) -> tuple[int, str]:
    """Run `dart doc` with a live status line; return (exit code, full output).

    Exit-code semantics are unchanged from the old blocking call: the caller
    still decides success/failure (including the known CRLF crash) from these.
    """
    stamp = datetime.now().strftime("%I:%M:%S %p")  # 12-hour clock per house rule.
    ui.print_info(f"Running dart doc, started {stamp}")
    prog = DocProgress()
    proc = subprocess.Popen(
        ["dart", "doc"], cwd=project_dir, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True, shell=platform_mod.get_shell_mode(),
        encoding="utf-8", errors="replace",
    )
    reader = threading.Thread(target=_read_stdout, args=(proc, prog), daemon=True)
    reader.start()
    while proc.poll() is None:
        print("\r" + render(prog).ljust(78)[:140], end="", flush=True)
        time.sleep(0.5)
    reader.join()  # Drain remaining lines before reading the final state.
    print("\r" + render(prog), flush=True)
    return proc.returncode, "\n".join(prog.lines)


def report_diagnostics(output: str) -> None:
    """Print warnings/errors collected from dartdoc output (end of run)."""
    found = diagnostics(output.splitlines())
    for line in found:
        ui.print_warning(line.strip())
