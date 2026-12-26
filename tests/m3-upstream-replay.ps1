$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$rpc = Join-Path $root '_build\native\debug\build\spike\rpc_probe\rpc_probe.exe'
function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); try { & $rpc shutdown *> $null } catch {}; exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }
New-Item -ItemType Directory -Force -Path (Join-Path $root '_build\m2') | Out-Null
[IO.File]::WriteAllText((Join-Path $root '_build\m2\big.txt'), ('x' * 20000), [Text.UTF8Encoding]::new($false))
$data = Join-Path $root '_build\m3-upstream-replay-data'
if (Test-Path $data) { Remove-Item -Recurse -Force $data }
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = 'm3-upstream-replay-' + $PID
$env:CONTEXT_MOON_IDLE_MS = '1800000'

Write-Output '=== Claude Code 2.1.283-shaped replay ==='
$f = 'tests\fixtures\official\claude-session-start.json'
$cs = ((Get-Content -Raw $f) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $cs -match 'hookSpecificOutput' -and $cs -match 'SessionStart' -and $cs -match 'ctx_resume') 'SessionStart context shape'
$cs2 = ((Get-Content -Raw $f) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($cs2.Trim().Length -eq 0) 'SessionStart hint once per session'
$f = 'tests\fixtures\official\claude-user-prompt.json'
$cup = ((Get-Content -Raw $f) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $cup.Trim().Length -eq 0) 'UserPromptSubmit records silently'
$f = 'tests\fixtures\official\claude-pre-bash.json'
$cpre = ((Get-Content -Raw $f) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $cpre.Trim().Length -eq 0) 'PreToolUse unrelated Bash allows silently'
$f = 'tests\fixtures\official\claude-post-bash-small.json'
$cpost = ((Get-Content -Raw $f) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $cpost.Trim().Length -eq 0) 'PostToolUse small output stays silent'
$f = 'tests\fixtures\official\claude-pre-read-big.json'
$cread = ((Get-Content -Raw $f) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($cread -match 'hookSpecificOutput' -and $cread -match 'permissionDecision' -and $cread -match 'deny') 'PreToolUse large Read denied'
$f = 'tests\fixtures\official\claude-post-bash-big.json'
$cbig = ((Get-Content -Raw $f) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($cbig -match 'hookSpecificOutput' -and $cbig -match 'updatedToolOutput' -and $cbig -match 'indexed as' -and $cbig -match 'officialreplaytoken') 'PostToolUse large Bash replaced with selected lines'
$f = 'tests\fixtures\official\claude-post-edit-small.json'
$cedit = ((Get-Content -Raw $f) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $cedit.Trim().Length -eq 0) 'PostToolUse small Edit stays silent'
$f = 'tests\fixtures\official\claude-post-webfetch-big.json'
$cidx = ((Get-Content -Raw $f) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($cidx -match 'updatedToolOutput' -and $cidx -match 'indexed as' -and $cidx -match 'officialindextoken') 'PostToolUse large WebFetch replaced with selected lines'
$f = 'tests\fixtures\official\claude-failure-small.json'
$cfail = ((Get-Content -Raw $f) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $cfail.Trim().Length -eq 0) 'PostToolUseFailure stays silent'
$f = 'tests\fixtures\official\claude-pre-read-big.json'
$unknown = ((Get-Content -Raw $f) | & $exe hook --agent unknown-agent 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $unknown.Trim().Length -eq 0) 'unknown agent fails open'

Write-Output '=== Codex 0.156.1-shaped replay ==='
$f = 'tests\fixtures\official\codex-session-start.json'
$xs = ((Get-Content -Raw $f) | & $exe hook --agent codex 2>$null | Out-String)
Check ($xs -match 'hookSpecificOutput' -and $xs -match 'SessionStart' -and $xs -match 'additionalContext') 'Codex SessionStart uses Claude shape'
$f = 'tests\fixtures\official\codex-user-prompt.json'
$xup = ((Get-Content -Raw $f) | & $exe hook --agent codex 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $xup.Trim().Length -eq 0) 'Codex UserPromptSubmit records silently'
$f = 'tests\fixtures\official\codex-pre-read-big.json'
$xread = ((Get-Content -Raw $f) | & $exe hook --agent codex 2>$null | Out-String)
Check ($xread -match 'hookSpecificOutput' -and $xread -match 'permissionDecision' -and $xread -match 'deny') 'Codex PreToolUse large read denied in Claude shape'
$f = 'tests\fixtures\official\codex-post-big.json'
$xbig = ((Get-Content -Raw $f) | & $exe hook --agent codex 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $xbig.Trim().Length -eq 0) 'Codex PostToolUse indexes without replace patch'

Write-Output '=== DB checks ==='
$db = (Get-ChildItem (Join-Path $data 'projects') -Recurse -Filter context.db | Select-Object -First 1).FullName
$dbv = (& node 'tests\fixtures\verify_m3_upstream_replay.mjs' $db 2>&1 | Out-String)
$dbv
Check ($LASTEXITCODE -eq 0 -and $dbv -match 'M3_UPSTREAM_REPLAY_DB_OK') 'replay side effects persisted'
& $rpc shutdown *> $null
Write-Output 'M3_UPSTREAM_REPLAY_OK'