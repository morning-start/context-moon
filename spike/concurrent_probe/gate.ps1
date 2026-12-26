$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location $root
function Info($m) { Write-Output $m }
Write-Output '=== build ==='
& moon build --target native *> $null
if ($LASTEXITCODE -ne 0) { Write-Output 'BUILD_FAILED'; exit 1 }
$exe = Join-Path $root '_build\native\debug\build\spike\concurrent_probe\concurrent_probe.exe'
$dir = Join-Path $root '_build\concurrent-probe'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Get-ChildItem $dir -File -Filter 'race.db*' -ErrorAction SilentlyContinue | Remove-Item -Force
$db = Join-Path $dir 'race.db'
$n = 80
$iters = 2000
Write-Output ('=== init fresh db ===')
& $exe init $db
if ($LASTEXITCODE -ne 0) { Write-Output 'INIT_FAILED'; exit 1 }
$outA = Join-Path $dir 'workerA.out'; $outB = Join-Path $dir 'workerB.out'; $outR = Join-Path $dir 'reader.out'
$pA = Start-Process -FilePath $exe -ArgumentList @('worker', $db, 'A', "$n") -PassThru -NoNewWindow -RedirectStandardOutput $outA
$hA = $pA.Handle
$pB = Start-Process -FilePath $exe -ArgumentList @('worker', $db, 'B', "$n") -PassThru -NoNewWindow -RedirectStandardOutput $outB
$hB = $pB.Handle
$pR = Start-Process -FilePath $exe -ArgumentList @('reader', $db, "$iters") -PassThru -NoNewWindow -RedirectStandardOutput $outR
$hR = $pR.Handle
$pA.WaitForExit(); $pB.WaitForExit(); $pR.WaitForExit()
foreach ($p in @($pA, $pB, $pR)) { $p.Refresh() }
Write-Output ('workerA exit=' + $pA.ExitCode + ' ' + (Get-Content -Raw $outA).Trim())
Write-Output ('workerB exit=' + $pB.ExitCode + ' ' + (Get-Content -Raw $outB).Trim())
Write-Output ('reader  exit=' + $pR.ExitCode + ' ' + (Get-Content -Raw $outR).Trim())
if ($pA.ExitCode -ne 0 -or $pB.ExitCode -ne 0 -or $pR.ExitCode -ne 0) { Write-Output 'GATE_FAILED concurrent worker/reader failure'; exit 1 }
Write-Output '=== verify ==='
& $exe verify $db A B $n
if ($LASTEXITCODE -ne 0) { Write-Output 'GATE_FAILED verify'; exit 1 }
Write-Output 'CONCURRENCY_GATE_OK'