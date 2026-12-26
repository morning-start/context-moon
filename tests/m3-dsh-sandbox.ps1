$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$rpc = Join-Path $root '_build\native\debug\build\spike\rpc_probe\rpc_probe.exe'
function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); try { & $rpc shutdown *> $null } catch {}; exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }
if (-not (Get-Command dsh -ErrorAction SilentlyContinue)) { Fail 'dsh CLI not found; sandbox test requires a DSH installation' }
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }
New-Item -ItemType Directory -Force -Path (Join-Path $root '_build\m2') | Out-Null
[IO.File]::WriteAllText((Join-Path $root '_build\m2\big.txt'), ('x' * 20000), [Text.UTF8Encoding]::new($false))
$lines = 1..800 | ForEach-Object { 'dshrealtoken line ' + $_ + ' shared context payload' }
[IO.File]::WriteAllLines((Join-Path $root '_build\m2\dsh-post-big.txt'), $lines, [Text.UTF8Encoding]::new($false))

# Isolated DSH_HOME and headless profile: never touch the user's profile.
$homeDir = Join-Path $root '_build\dsh-sandbox-home'
if (Test-Path $homeDir) { Remove-Item -Recurse -Force $homeDir }
New-Item -ItemType Directory -Force -Path $homeDir | Out-Null
$env:DSH_HOME = $homeDir
& dsh sandbox-test --from-default-profile headless --dump-config *> (Join-Path $root '_build\dsh-sandbox-default-config.log')
& dsh plugin --profile sandbox-test add (Join-Path $root 'hosts\dsh') *> (Join-Path $root '_build\dsh-sandbox-add.log')
if ($LASTEXITCODE -ne 0) { Fail 'install hosts/dsh into sandbox profile' }
& dsh plugin --profile sandbox-test add (Join-Path $root 'tests\fixtures\dsh-sandbox-probe') *> (Join-Path $root '_build\dsh-sandbox-add-probe.log')
if ($LASTEXITCODE -ne 0) { Fail 'install sandbox probe into sandbox profile' }
& dsh --profile sandbox-test --dump-config *> (Join-Path $root '_build\dsh-sandbox-config.log')
Check ((Get-Content (Join-Path $root '_build\dsh-sandbox-config.log') -Raw) -match 'id: context-moon') 'sandbox profile composes context-moon row'

$data = Join-Path $root '_build\dsh-sandbox-data'
if (Test-Path $data) { Remove-Item -Recurse -Force $data }
$env:CONTEXT_MOON_BIN = $exe
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = 'dsh-sandbox-' + $PID
$env:CONTEXT_MOON_IDLE_MS = '5000'
$env:DSH_PROBE_OUT = Join-Path $root '_build\dsh-sandbox-probe.jsonl'
if (Test-Path $env:DSH_PROBE_OUT) { Remove-Item $env:DSH_PROBE_OUT }
# Keep the run credential-free: this gate verifies plugin activation and tool/hook paths, not a model turn.
$env:DEEPSEEK_API_KEY = ''
& dsh --profile sandbox-test --json 'Reply with OK. Do not call any tools.' *> (Join-Path $root '_build\dsh-sandbox-run.log')
if (-not (Test-Path $env:DSH_PROBE_OUT)) { Fail 'sandbox probe produced no output' }
$records = Get-Content $env:DSH_PROBE_OUT | ForEach-Object { $_ | ConvertFrom-Json }
$ctxRecord = $records | Where-Object { $_.event -eq 'agent/pre-step' } | Select-Object -First 1
if (-not $ctxRecord) { $ctxRecord = $records | Where-Object { $_.event -eq 'session/created' } | Select-Object -First 1 }
$expected = @('ctx_index','ctx_search','ctx_resume','ctx_stats','ctx_purge','ctx_doctor')
$have = @($ctxRecord.ctxNames)
Check (($expected | Where-Object { $_ -notin $have }).Count -eq 0) 'sandbox DSH sees all ctx_* tools'
$pre = ($records | Where-Object { $_.event -eq 'pre-probe' } | Select-Object -First 1).results | Select-Object -First 1
Check ($pre.isError -eq $true -and $pre.text -match 'context-mode:') 'sandbox DSH pre hook denies unbounded big read'
$post = ($records | Where-Object { $_.event -eq 'post-probe' } | Select-Object -First 1).results | Select-Object -First 1
Check ($post.text -match 'indexed as') 'sandbox DSH post hook replaces large text result'
$search = ($records | Where-Object { $_.event -eq 'search-probe' } | Select-Object -First 1).results | Select-Object -First 1
Check ($search.text -match 'dshrealtoken') 'sandbox DSH ctx_search finds indexed content'
& $rpc shutdown *> $null
Write-Output 'M3_DSH_SANDBOX_OK'