#!/usr/bin/env bash
# Smoke-test a compiled saropa_scan binary. Usage: smoke_test.sh <abs-path-to-exe> <abs-path-to-demo-dir>
# Runs from a throwaway cwd to prove the embedded catalog / library index do not depend on the checkout.
set -euo pipefail
exe="$1"; demo="$2"
work="$(mktemp -d)"; cp -R "$demo" "$work/demo"; cd "$work"
"$exe" --version
"$exe" doctor --json > doctor.json
python3 - <<'PY'
import json,sys
d=json.load(open('doctor.json'))
txt=json.dumps(d).lower()
if '"fail"' in txt: sys.exit('doctor reported a failing check: '+txt[:2000])
if 'catalog' not in txt: sys.exit('doctor output has no catalog check')
print('doctor ok')
PY
set +e; "$exe" scan -f json "$work/demo" > scan.json; code=$?; set -e
# exit 0 = clean, 1 = findings above failOn threshold; anything else is a crash.
[ "$code" -le 1 ] || { echo "scan exited $code"; exit 1; }
python3 -c "import json;json.load(open('scan.json'));print('scan json ok')"
