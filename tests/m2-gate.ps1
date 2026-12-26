$ErrorActionPreference = 'Continue'
$script:daemonProc = $null
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$rpc = Join-Path $root '_build\native\debug\build\spike\rpc_probe\rpc_probe.exe'
$logs = Join-Path $root '_build\m2-gate-logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $root '_build\m2') | Out-Null
function Fail([string]$msg) {
  Write-Output ('FAIL: ' + $msg)
  if ($script:daemonProc -ne $null) {
    try { & $rpc shutdown *> $null } catch { }
    try { if (-not $script:daemonProc.HasExited) { [void]$script:daemonProc.WaitForExit(3000) } } catch { }
    try { if (-not $script:daemonProc.HasExited) { Stop-Process -Id $script:daemonProc.Id -Force -ErrorAction SilentlyContinue } } catch { }
  }
  exit 1
}
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }

Write-Output '=== build ==='
& moon build --target native *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }

$key = 'm2-gate-' + $PID
$data = Join-Path $root '_build\m2-gate'
if (Test-Path $data) { Remove-Item -Recurse -Force $data }
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = $key
$env:CONTEXT_MOON_SESSION_ID = 'mcp-session'
$env:CONTEXT_MOON_NO_AUTOSTART = '0'

Write-Output '=== step 1: daemon + session RPCs ==='
$dout = Join-Path $logs 'daemon.out'; $derr = Join-Path $logs 'daemon.err'
$p = Start-Process -FilePath $exe -ArgumentList 'daemon' -PassThru -NoNewWindow -RedirectStandardOutput $dout -RedirectStandardError $derr
$h = $p.Handle
$script:daemonProc = $p
$hout = ''; $healthy = $false
for ($i = 0; $i -lt 50; $i++) { $hout = (& $rpc health 2>$null | Out-String); if ($hout -match '"ok":true') { $healthy = $true; break }; Start-Sleep -Milliseconds 200 }
Check $healthy 'daemon health'
$sStart = (& $rpc rawfile 'tests\fixtures\session-start.json' | Out-String)
Check ($sStart -match '"ok":true' -and $sStart -match 'ctx_resume') 'session.start'
$sPrompt = (& $rpc rawfile 'tests\fixtures\session-prompt.json' | Out-String)
Check ($sPrompt -match '"ok":true') 'session.prompt'
$sState = (& $rpc rawfile 'tests\fixtures\session-state.json' | Out-String)
Check ($sState -match 'remember session A' -and $sState -match 'Context Mode state') 'session.state has prompt'
$sOther = (& $rpc rawfile 'tests\fixtures\session-other-state.json' | Out-String)
Check ($sOther -match 'no journal events' -and $sOther -notmatch 'remember session A') 'state session isolation'
$sCompact = (& $rpc rawfile 'tests\fixtures\session-compact.json' | Out-String)
Check ($sCompact -match 'remember session A') 'session.compact state block'

Write-Output '=== step 2: 100KB PostToolUse replacement + search ==='
$lines = 1..2500 | ForEach-Object { 'big fixture line ' + $_ + ' shared context m2bigtoken' }
$hookObj = [ordered]@{ session_id = 'big-session'; cwd = $root.Replace('\', '/'); hook_event_name = 'PostToolUse'; tool_name = 'Bash'; tool_input = @{ command = 'cat big' }; tool_response = @{ interrupted = $false; stdout = ($lines -join "`n"); stderr = '' } }
$bigHookPath = Join-Path $root '_build\m2\big-hook.json'
[IO.File]::WriteAllText($bigHookPath, ($hookObj | ConvertTo-Json -Compress -Depth 6), [Text.UTF8Encoding]::new($false))
$bigHookOut = ((Get-Content -Raw $bigHookPath) | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $bigHookOut -match 'updatedToolOutput' -and $bigHookOut -match 'indexed as' -and $bigHookOut.Length -lt 2000) '100KB hook replaced with bounded pointer'
$bigSearchOut = ((Get-Content -Raw 'tests\fixtures\mcp-m2-bigsearch.jsonl') | & $exe mcp 2>$null | Out-String)
Set-Item Env:CONTEXT_MOON_SESSION_ID 'big-session'
$bigSearchOut = ((Get-Content -Raw 'tests\fixtures\mcp-m2-bigsearch.jsonl') | & $exe mcp 2>$null | Out-String)
Check ($bigSearchOut -match 'm2bigtoken' -and $bigSearchOut -match 'big fixture line') '100KB content searchable after replace'
Set-Item Env:CONTEXT_MOON_SESSION_ID 'mcp-session'

Write-Output '=== step 3: hook.pre deny/allow/fail-open ==='
$bigTxt = Join-Path $root '_build\m2\big.txt'
[IO.File]::WriteAllText($bigTxt, ('x' * 20000), [Text.UTF8Encoding]::new($false))
$preBig = ((Get-Content -Raw 'tests\fixtures\hook-pretooluse-big.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $preBig -match 'permissionDecision' -and $preBig -match 'deny' -and $preBig -notmatch 'ctx_execute') 'whole read >16KB denied without ctx_execute advice'
$preRange = ((Get-Content -Raw 'tests\fixtures\hook-pretooluse-ranged.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $preRange.Trim().Length -eq 0) 'ranged read allowed'
$preSmall = ((Get-Content -Raw 'tests\fixtures\hook-pretooluse-small.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $preSmall.Trim().Length -eq 0) 'small whole read allowed'
$env:CONTEXT_MODE_DATA_DIR = (Join-Path $root '_build\m2-gate-none')
$env:CONTEXT_MOON_IPC_KEY = ($key + '-none')
$env:CONTEXT_MOON_NO_AUTOSTART = '1'
$preFail = ((Get-Content -Raw 'tests\fixtures\hook-pretooluse-big.json') | & $exe hook --agent claude-code 2>$null | Out-String)
Check ($LASTEXITCODE -eq 0 -and $preFail.Trim().Length -eq 0) 'hook.pre fail-open when daemon unavailable'
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = $key
$env:CONTEXT_MOON_NO_AUTOSTART = '0'

Write-Output '=== step 4: admin tools via MCP ==='
$adminOut = ((Get-Content -Raw 'tests\fixtures\mcp-m2-admin.jsonl') | & $exe mcp 2>$null | Out-String)
Check ($adminOut -match 'context-moon stats' -and $adminOut -match 'sources = 1') 'ctx_stats'
Check ($adminOut -match 'result = OK') 'ctx_doctor tool'
Check ($adminOut -match 'purged \[session_id=mcp-session\]') 'ctx_purge'
Check ($adminOut -match 'No matches in scope session for: purgefeather') 'purge removed FTS hits'

Write-Output '=== step 5: doctor CLI ==='
$docOut = (& $exe doctor 2>&1 | Out-String)
Check ($LASTEXITCODE -eq 0 -and $docOut -match 'result = OK' -and $docOut -match 'user_version = 12') 'doctor healthy DB'
$badData = Join-Path $root '_build\m2-doctor-bad'
if (Test-Path $badData) { Remove-Item -Recurse -Force $badData }
$badDir = Join-Path $badData 'projects\5cda1540e92d2396'
New-Item -ItemType Directory -Force -Path $badDir | Out-Null
Set-Content -Path (Join-Path $badDir 'context.db') -Value 'not a database' -Encoding ascii
$env:CONTEXT_MODE_DATA_DIR = $badData
$docBad = (& $exe doctor 2>&1 | Out-String)
Check ($LASTEXITCODE -eq 1 -and $docBad -match 'doctor:') 'doctor corrupt DB exit 1'
$env:CONTEXT_MODE_DATA_DIR = $data

Write-Output '=== step 6: independent DB verification ==='
$db = (Get-ChildItem (Join-Path $data 'projects') -Recurse -Filter context.db | Select-Object -First 1).FullName
$vout = (& node 'tests\fixtures\verify_m2_gate.mjs' $db 2>&1 | Out-String)
Check ($LASTEXITCODE -eq 0 -and $vout -match 'M2_DB_OK') 'M2 DB verifier'

Write-Output '=== step 7: restart and state block persists ==='
$so = (& $rpc shutdown 2>&1 | Out-String)
Check ($so -match 'shutdown') 'shutdown accepted'
$p.WaitForExit(8000) | Out-Null; $p.Refresh()
Check ($p.HasExited -and $p.ExitCode -eq 0) 'daemon exited cleanly'
$env:CONTEXT_MOON_SESSION_ID = 'sess-A'
$resumeOut = ((Get-Content -Raw 'tests\fixtures\mcp-m2-resume.jsonl') | & $exe mcp 2>$null | Out-String)
Check ($resumeOut -match 'remember session A') 'session state survives daemon restart (autostart)'
& $rpc shutdown *> $null

Write-Output 'M2_GATE_OK'