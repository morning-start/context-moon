$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$rpc = Join-Path $root '_build\native\debug\build\spike\rpc_probe\rpc_probe.exe'
$logs = Join-Path $root '_build\m3-logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null
$script:daemonProc = $null
function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); try { & $rpc shutdown *> $null } catch {}; exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }

Write-Output '=== build ==='
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }

Write-Output '=== host configs ==='
$v = (& node 'tests\fixtures\validate_host_configs.mjs' 2>&1 | Out-String)
Check ($LASTEXITCODE -eq 0 -and $v -match 'HOST_CONFIG_OK') 'host manifests + hooks validate'

$key = 'm3-hooks-' + $PID
$data = Join-Path $root '_build\m3-hooks-data'
if (Test-Path $data) { Remove-Item -Recurse -Force $data }
New-Item -ItemType Directory -Force -Path (Join-Path $root '_build\m2') | Out-Null
[IO.File]::WriteAllText((Join-Path $root '_build\m2\big.txt'), ('x' * 20000), [Text.UTF8Encoding]::new($false))
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = $key
$env:CONTEXT_MOON_IDLE_MS = '1800000'

Write-Output '=== Claude Code hooks ==='
$cs = ((Get-Content -Raw 'tests\fixtures\claude-session-start.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($cs -match 'hookSpecificOutput' -and $cs -match 'SessionStart' -and $cs -match 'ctx_resume') 'Claude SessionStart context'
$cs2 = ((Get-Content -Raw 'tests\fixtures\claude-session-start.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $cs2.Trim().Length -eq 0) 'Claude SessionStart resume hint only once per session'
$unknown = ((Get-Content -Raw 'tests\fixtures\hook-pretooluse-big.json') | & $exe hook --agent unknown-agent 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $unknown.Trim().Length -eq 0) 'unknown agent id fails open'
$cup = ((Get-Content -Raw 'tests\fixtures\claude-user-prompt.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $cup.Trim().Length -eq 0) 'Claude UserPromptSubmit records silently'
$cpre = ((Get-Content -Raw 'tests\fixtures\hook-pretooluse-big.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($cpre -match 'hookSpecificOutput' -and $cpre -match 'permissionDecision' -and $cpre -match 'deny') 'Claude PreToolUse deny shape'
$cpost = ((Get-Content -Raw 'tests\fixtures\hook-posttooluse.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($cpost -match 'hookSpecificOutput' -and $cpost -match 'updatedToolOutput' -and $cpost -match 'indexed as') 'Claude PostToolUse replace shape'
$cfail = ((Get-Content -Raw 'tests\fixtures\claude-posttoolusefailure.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $cfail.Trim().Length -eq 0) 'Claude PostToolUseFailure indexes silently'
$cfailsmall = ((Get-Content -Raw 'tests\fixtures\claude-posttoolusefailure-small.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $cfailsmall.Trim().Length -eq 0) 'Claude small PostToolUseFailure stays silent'

Write-Output '=== Codex hooks ==='
$xs = ((Get-Content -Raw 'tests\fixtures\codex-session-start.json') | & $exe hook --agent codex 2>$null | Out-String)
Check ($xs -match 'hookSpecificOutput' -and $xs -match 'SessionStart' -and $xs -match 'additionalContext') 'Codex SessionStart Claude-shape context'
$xup = ((Get-Content -Raw 'tests\fixtures\codex-user-prompt.json') | & $exe hook --agent codex 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $xup.Trim().Length -eq 0) 'Codex UserPromptSubmit records silently'
$xpre = ((Get-Content -Raw 'tests\fixtures\codex-pretooluse-big.json') | & $exe hook --agent codex 2>$null | Out-String)
Check ($xpre -match 'hookSpecificOutput' -and $xpre -match 'permissionDecision' -and $xpre -match 'deny') 'Codex PreToolUse Claude-shape deny'
$xpost = ((Get-Content -Raw 'tests\fixtures\codex-posttooluse.json') | & $exe hook --agent codex 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $xpost.Trim().Length -eq 0) 'Codex PostToolUse indexes without a replace patch'

Write-Output '=== DB checks ==='
$db = (Get-ChildItem (Join-Path $data 'projects') -Recurse -Filter context.db | Select-Object -First 1).FullName
$dbv = (& node 'tests\fixtures\verify_m3_hooks.mjs' $db 2>&1 | Out-String)
Check ($LASTEXITCODE -eq 0 -and $dbv -match 'M3_HOOKS_DB_OK') 'hook side effects persisted'
& $rpc shutdown *> $null
Write-Output 'M3_HOOKS_OK'