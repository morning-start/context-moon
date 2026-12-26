$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
function Fail([string]$msg) {
  Write-Output ('FAIL: ' + $msg)
  exit 1
}
function Check([bool]$cond, [string]$name) {
  if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name }
}

$sessions = @('stress-s1', 'stress-s2', 'stress-s3', 'stress-s4')
$lines = 1200
$dir = Join-Path $root '_build\m2-stress'
$env:CONTEXT_MODE_DATA_DIR = $dir
if (Test-Path $dir) { Remove-Item -Recurse -Force $dir }
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$db = Join-Path $dir 'context.db'

Write-Output '=== build spike/stress_probe (native, debug) ==='
& moon build --target native spike/stress_probe *> $null
if ($LASTEXITCODE -ne 0) { Fail 'moon build spike/stress_probe' }
$exe = Join-Path $root '_build\native\debug\build\spike\stress_probe\stress_probe.exe'
Check (Test-Path $exe) ('probe exe built: ' + $exe)

Write-Output '=== init fresh isolated db (single process; concurrent Store::open on a fresh db would race schema init) ==='
$initOut = (& $exe init $db 2>&1 | Out-String)
Write-Output $initOut.Trim()
Check ($LASTEXITCODE -eq 0 -and $initOut -match 'STRESS_INIT_OK') 'init fresh db'

Write-Output ('=== concurrent index: 4 processes x ' + $lines + ' lines (~155KB each) ===')
$procs = @()
$outFiles = @()
$errFiles = @()
foreach ($s in $sessions) {
  $outFile = Join-Path $dir ($s + '.out')
  $errFile = Join-Path $dir ($s + '.err')
  $p = Start-Process -FilePath $exe -ArgumentList @('index', ('"' + $db + '"'), $s, "$lines") -PassThru -NoNewWindow -RedirectStandardOutput $outFile -RedirectStandardError $errFile
  $handle = $p.Handle
  $procs += $p
  $outFiles += $outFile
  $errFiles += $errFile
}
for ($i = 0; $i -lt $procs.Count; $i++) { $procs[$i].WaitForExit(); $procs[$i].Refresh() }

$allExitZero = $true
$startTimes = @()
$endTimes = @()
for ($i = 0; $i -lt $procs.Count; $i++) {
  $txt = ''
  if (Test-Path $outFiles[$i]) { $txt = ((Get-Content -Raw $outFiles[$i]) + '').Trim() }
  $errTxt = ''
  if (Test-Path $errFiles[$i]) { $errTxt = ((Get-Content -Raw $errFiles[$i]) + '').Trim() }
  Write-Output ('[{0}] exit={1} {2}' -f $sessions[$i], $procs[$i].ExitCode, $txt)
  if ($errTxt.Length -gt 0) { Write-Output ('[{0}] stderr: {1}' -f $sessions[$i], $errTxt) }
  if ($procs[$i].ExitCode -ne 0) { $allExitZero = $false }
  $pattern = 'STRESS_INDEX_OK session=' + [regex]::Escape($sessions[$i]) + ' bytes=(\d+) chunks=(\d+) started_at=(\d+) finished_at=(\d+)'
  if ($txt -match $pattern) {
    $bytes = [int]$Matches[1]
    $chunks = [int]$Matches[2]
    $startTimes += [long]$Matches[3]
    $endTimes += [long]$Matches[4]
    if ($bytes -lt 100000) { $allExitZero = $false; Write-Output ('FAIL bytes<100000 for ' + $sessions[$i]) }
    if ($chunks -ne $lines) { $allExitZero = $false; Write-Output ('FAIL chunks!=lines for ' + $sessions[$i]) }
  } else {
    $allExitZero = $false
    Write-Output ('FAIL could not parse STRESS_INDEX_OK for ' + $sessions[$i])
  }
}
Check $allExitZero 'all 4 index processes exit 0 with bytes>=100000 and chunks=lines'
Check ($startTimes.Count -eq 4) 'parsed 4 index timing windows'
$maxStart = ($startTimes | Measure-Object -Maximum).Maximum
$minEnd = ($endTimes | Measure-Object -Minimum).Minimum
Write-Output ('index windows: max(start)=' + $maxStart + ' min(end)=' + $minEnd + ' (overlap when max(start) < min(end))')
Check ($maxStart -lt $minEnd) 'all 4 index transactions overlap in time (real concurrency)'

Write-Output '=== probe verify (read-only open: sources/chunks/line_units, unique tokens, integrity) ==='
$verifyOut = (& $exe verify $db @sessions 2>&1 | Out-String)
Write-Output $verifyOut.Trim()
Check ($LASTEXITCODE -eq 0 -and $verifyOut -match 'STRESS_VERIFY_OK sessions=4') 'probe verify'

Write-Output '=== node:sqlite independent verification ==='
$nodeOut = (& node 'tests\fixtures\verify_stress.mjs' $db "$lines" @sessions 2>&1 | Out-String)
Write-Output $nodeOut.Trim()
Check ($LASTEXITCODE -eq 0 -and $nodeOut -match 'M2_STRESS_DB_OK') 'node:sqlite verifier (user_version/FTS every token/integrity)'

Write-Output 'M2_STRESS_OK'
