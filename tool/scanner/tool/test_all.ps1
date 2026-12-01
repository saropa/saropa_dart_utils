# Run the scanner test suites. Usage: tool/test_all.ps1 [fast|slow|all|ci] [extra dart test args]
#   fast (default) skips tagged slow/exec/git/network/memory tests; slow = only those; all = everything -j 1; ci = everything -j 2
# $env:JOBS overrides concurrency.
param([string]$Mode = 'fast', [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest)
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')
function J($d) { if ($env:JOBS) { $env:JOBS } else { $d } }
switch ($Mode) {
  'fast' { dart test -j (J 2) @Rest }
  'slow' { dart test -P all -j (J 1) -t 'slow || exec || git || network || memory' @Rest }
  'all'  { dart test -P all -j (J 1) @Rest }
  'ci'   { dart test -P ci -j (J 2) @Rest }
  default { Write-Error "usage: test_all.ps1 [fast|slow|all|ci]"; exit 64 }
}
exit $LASTEXITCODE
