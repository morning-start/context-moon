$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$rpc = Join-Path $root '_build\native\debug\build\spike\rpc_probe\rpc_probe.exe'
function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); try { & $rpc shutdown *> $null } catch {}; exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }
Write-Output '=== build ==='
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }
Write-Output '=== DSH extension harness ==='
$key = 'm3-dsh-' + $PID
$data = Join-Path $root '_build\m3-dsh-data'
if (Test-Path $data) { Remove-Item -Recurse -Force $data }
New-Item -ItemType Directory -Force -Path (Join-Path $root '_build\m2') | Out-Null
[IO.File]::WriteAllText((Join-Path $root '_build\m2\big.txt'), ('x' * 20000), [Text.UTF8Encoding]::new($false))
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = $key
$env:CONTEXT_MOON_IDLE_MS = '1800000'
$out = (& node 'tests\fixtures\dsh_plugin_harness.mjs' $exe 2>&1 | Out-String)
Write-Output $out
if ($LASTEXITCODE -ne 0 -or $out -notmatch 'DSH_EXTENSION_OK') { Fail 'dsh extension harness' }
$db = (Get-ChildItem (Join-Path $data 'projects') -Recurse -Filter context.db | Select-Object -First 1).FullName
$dbv = (& node 'tests\fixtures\verify_m3_dsh.mjs' $db 2>&1 | Out-String)
Write-Output $dbv
if ($LASTEXITCODE -ne 0 -or $dbv -notmatch 'DSH_DB_OK') { Fail 'dsh db checks' }
& $rpc shutdown *> $null
Write-Output 'M3_DSH_OK'