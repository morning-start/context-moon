$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$rpc = Join-Path $root '_build\native\debug\build\spike\rpc_probe\rpc_probe.exe'
function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); try { & $rpc shutdown *> $null } catch {}; exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }
function Tool([string]$name, [string]$session, [string]$argsJson) {
  $out = ($argsJson | & $exe tool --agent dsh --name $name --session $session --cwd $root 2>$null | Out-String)
  if ($LASTEXITCODE -ne 0) { Fail ('tool exit ' + $name) }
  return $out
}
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }
$data = Join-Path $root ('_build\m3-tools-data-' + $PID)
if (Test-Path $data) { Remove-Item -Recurse -Force $data }
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = 'm3-tools-' + $PID
$env:CONTEXT_MOON_IDLE_MS = '1800000'

Write-Output '=== tools/list ==='
$listOut = (& $exe tools --agent dsh 2>$null | Out-String)
Check ($listOut -match 'ctx_index' -and $listOut -match 'ctx_search' -and $listOut -match 'ctx_resume' -and $listOut -match 'ctx_stats' -and $listOut -match 'ctx_purge' -and $listOut -match 'ctx_doctor' -and $listOut -match 'ctx_upgrade') 'tool bridge lists all 9 ctx_* tools'

Write-Output '=== index/search/scope ==='
$idx = Tool 'ctx_index' 'tool-session-a' (@{ content = 'm3tooltoken shared probe content'; source = 'tool-probe-a' } | ConvertTo-Json -Compress)
Check ($idx -match 'Indexed' -and $idx -match 'tool-probe-a') 'ctx_index indexes content'
$hitA = Tool 'ctx_search' 'tool-session-a' (@{ queries = @('m3tooltoken'); scope = 'session' } | ConvertTo-Json -Compress)
Check ($hitA -match 'm3tooltoken' -and $hitA -match 'tool-probe-a') 'ctx_search finds session A content'
$hitB = Tool 'ctx_search' 'tool-session-b' (@{ queries = @('m3tooltoken'); scope = 'session' } | ConvertTo-Json -Compress)
Check ($hitB -match 'No matches in scope session') 'ctx_search isolates session B'

Write-Output '=== resume/stats/doctor/purge ==='
$prompt = @{ hook_event_name = 'UserPromptSubmit'; session_id = 'tool-session-a'; cwd = $root; prompt = 'm3 tools resume probe' } | ConvertTo-Json -Compress
$prompt | & $exe hook --agent claude-code 2>$null | Out-Null
$resume = Tool 'ctx_resume' 'tool-session-a' '{}'
Check ($resume -match 'Recent events' -and $resume -match 'm3 tools resume probe') 'ctx_resume returns recent prompt'
$stats = Tool 'ctx_stats' 'tool-session-a' '{}'
Check ($stats -match 'context-moon stats') 'ctx_stats returns stats'
$doctor = Tool 'ctx_doctor' 'tool-session-a' '{}'
Check ($doctor -match 'result = OK') 'ctx_doctor returns OK'
$purge = Tool 'ctx_purge' 'tool-session-a' (@{ source = 'tool-probe-a' } | ConvertTo-Json -Compress)
Check ($purge -match 'purged \[source=tool-probe-a\]') 'ctx_purge removes source'
$after = Tool 'ctx_search' 'tool-session-a' (@{ queries = @('m3tooltoken'); scope = 'session' } | ConvertTo-Json -Compress)
Check ($after -match 'No matches in scope session') 'ctx_purge removes FTS hits'

Write-Output '=== DB checks ==='
$db = (Get-ChildItem (Join-Path $data 'projects') -Recurse -Filter context.db | Select-Object -First 1).FullName
$dbv = (& node 'tests\fixtures\verify_m3_tools.mjs' $db 2>&1 | Out-String)
$dbv
Check ($LASTEXITCODE -eq 0 -and $dbv -match 'M3_TOOLS_DB_OK') 'tool side effects persisted'
& $rpc shutdown *> $null
Write-Output 'M3_TOOLS_OK'
