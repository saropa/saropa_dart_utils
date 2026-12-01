#!/usr/bin/env bash
# Run the scanner test suites. Usage: tool/test_all.sh [fast|slow|all|ci] [extra dart test args...]
#   fast (default)  tagged slow/exec/git/network/memory tests are skipped (< 60 s)
#   slow            ONLY the tagged tests (slow, exec, git, network, memory), -j 1
#   all             everything, -j 1 (lowest memory)
#   ci              everything, -j 2
# Env: JOBS=<n> overrides concurrency. Runs at low priority; one heavy process at a time.
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-fast}"; [ $# -gt 0 ] && shift
run() { if command -v nice >/dev/null 2>&1; then nice -n 10 dart test "$@"; else dart test "$@"; fi; }
case "$mode" in
  fast) run -j "${JOBS:-2}" "$@" ;;
  slow) run -P all -j "${JOBS:-1}" -t 'slow || exec || git || network || memory' "$@" ;;
  all)  run -P all -j "${JOBS:-1}" "$@" ;;
  ci)   run -P ci -j "${JOBS:-2}" "$@" ;;
  *) echo "usage: $0 [fast|slow|all|ci] [dart test args]" >&2; exit 64 ;;
esac
