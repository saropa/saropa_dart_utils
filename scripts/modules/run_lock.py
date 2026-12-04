"""One test runner per checkout.

Two runners on one checkout would hand out the same slot numbers, and so share
kernel cache files and build/unit_test_assets. An operating system file lock
guards against that: the OS drops it when the holder exits or is killed, so a
leftover lock file never blocks a later run and needs no cleanup. A second
runner is refused rather than queued, so it never sits silent.

Not covered: flutter processes that outlive a killed runner hold no lock.
"""

from __future__ import annotations

import errno
import os
from contextlib import contextmanager
from pathlib import Path
from typing import Iterator

from . import platform as platform_mod

LOCK_RELATIVE = Path("build") / "test_runner.lock"
# The locked byte sits far past the owner text, because a Windows byte lock also
# blocks reads, and a refused runner has to read who holds the lock.
LOCK_BYTE = 1 << 20
# Errors meaning "someone else holds it": EACCES and EDEADLK from msvcrt, EAGAIN
# from flock. Anything else (such as a file system without locking) is a fault.
CONTENTION_ERRNOS = frozenset({errno.EACCES, errno.EAGAIN, errno.EDEADLK})


class CheckoutBusy(RuntimeError):
    """Another test runner holds this checkout."""


def _set_lock(fd: int, locked: bool) -> None:
    """Take (without waiting) or release the lock on `fd`; OSError if taken."""
    # Imported here because each module exists on only one family of systems.
    if platform_mod.is_windows():
        import msvcrt

        os.lseek(fd, LOCK_BYTE, os.SEEK_SET)  # msvcrt locks from the position.
        msvcrt.locking(fd, msvcrt.LK_NBLCK if locked else msvcrt.LK_UNLCK, 1)
    else:
        import fcntl

        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB if locked else fcntl.LOCK_UN)


def _busy_message(fd: int, path: Path) -> str:
    """Explain the refusal, naming the last process id written to the file."""
    os.lseek(fd, 0, os.SEEK_SET)
    owner = os.read(fd, 32).decode("ascii", "replace").strip() or "unknown"
    # "Last recorded": the text outlives its writer, and a new holder has the
    # lock for a moment before it replaces the previous id.
    return (f"Another test runner is using this checkout (lock: {path}, last "
            f"recorded owner: PID {owner}). Wait for it to finish, or stop it.")


def _record_owner(fd: int) -> None:
    """Replace the lock file's text with this process id."""
    os.ftruncate(fd, 0)
    os.lseek(fd, 0, os.SEEK_SET)
    os.write(fd, str(os.getpid()).encode("ascii"))


@contextmanager
def checkout_lock(project_dir: Path) -> Iterator[None]:
    """Hold the checkout's runner lock for the block; raise CheckoutBusy if held."""
    path = project_dir / LOCK_RELATIVE
    path.parent.mkdir(parents=True, exist_ok=True)  # build/ may not exist yet.
    # No O_TRUNC: opening must not erase the current holder's process id.
    fd = os.open(path, os.O_RDWR | os.O_CREAT)
    try:
        try:
            _set_lock(fd, True)
        except OSError as err:
            # Reporting another failure as "busy" would send the operator
            # looking for a runner that does not exist.
            if err.errno not in CONTENTION_ERRNOS:
                raise
            raise CheckoutBusy(_busy_message(fd, path)) from err
        try:
            _record_owner(fd)
            yield
        finally:
            _set_lock(fd, False)
    finally:
        os.close(fd)  # The file stays: deleting it would race a new holder.
