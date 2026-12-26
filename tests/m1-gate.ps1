$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$rpc = Join-Path $root '_build\native\debug\build\spike\rpc_probe\rpc_probe.exe'
$logs = Join-Path $root '_build\m1-gate-logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null

function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }

Write-Output '=== build ==='
& moon build --target native *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }

$key = 'm1-gate-' + $PID
$data = Join-Path $root '_build\m1-gate'
if (Test-Path $data) { Remove-Item -Recurse -Force $data }
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = $key
$env:CONTEXT_MOON_SESSION_ID = 'mcp-session'
$env:CONTEXT_MOON_NO_AUTOSTART = '0'

Write-Output '=== step 1: daemon starts, health ==='
$dout = Join-Path $logs 'daemon.out'; $derr = Join-Path $logs 'daemon.err'
$p = Start-Process -FilePath $exe -ArgumentList 'daemon' -PassThru -NoNewWindow -RedirectStandardOutput $dout -RedirectStandardError $derr
$h = $p.Handle
$hout = ''; $healthy = $false
for ($i = 0; $i -lt 50; $i++) {
  $hout = (& $rpc health 2>$null | Out-String)
  if ($hout -match '"ok":true') { $healthy = $true; break }
  Start-Sleep -Milliseconds 200
}
Check $healthy 'health responds'
Check ($hout -match '"protocol":1' -and $hout -match '"schema":12') 'health protocol/schema'
Write-Output ('health=' + $hout.Trim())

Write-Output '=== step 2: second daemon refused ==='
$o2 = Join-Path $logs 'daemon2.out'; $e2 = Join-Path $logs 'daemon2.err'
$p2 = Start-Process -FilePath $exe -ArgumentList 'daemon' -PassThru -NoNewWindow -RedirectStandardOutput $o2 -RedirectStandardError $e2
$h2 = $p2.Handle; $p2.WaitForExit(8000) | Out-Null; $p2.Refresh()
$t2 = (Get-Content -Raw $o2)
Check ($p2.ExitCode -eq 2 -and $t2 -match 'SERVER_REFUSED') 'second daemon refused'

Write-Output '=== step 3: MCP handshake + tools/list + tools/call ==='
$mcpErr = Join-Path $logs 'mcp.err'
$mcpOut = ((Get-Content -Raw 'tests\fixtures\mcp-m1-input.jsonl') | & $exe mcp 2>$mcpErr | Out-String)
Check ($LASTEXITCODE -eq 0) 'mcp exit'
Check ($mcpOut -match '"name":"ctx_index"' -and $mcpOut -match '"name":"ctx_search"' -and $mcpOut -match '"name":"ctx_resume"') 'tools/list has 3 tools'
Check ($mcpOut -match 'Indexed' -and $mcpOut -match 'Matches in scope session' -and $mcpOut -match 'quillfeather') 'ctx_index + ctx_search via MCP'
Check ($mcpOut -match '"isError":false') 'tool result not error'

Write-Output '=== step 4: hook PostToolUse replace ==='
$hookErr = Join-Path $logs 'hook.err'
$hookOut = ((Get-Content -Raw 'tests\fixtures\hook-posttooluse.json') | & $exe hook --agent claude-code 2>$hookErr | Out-String)
Check ($LASTEXITCODE -eq 0) 'hook exit'
Check ($hookOut -match 'updatedToolOutput' -and $hookOut -match 'indexed as') 'hook returned replacement'
Check ($hookOut.Length -lt 2000) 'hook output is bounded'

Write-Output '=== step 5: DB rows readable by independent reader ==='
$db = (Get-ChildItem (Join-Path $data 'projects') -Recurse -Filter context.db | Select-Object -First 1).FullName
$vout = (& node 'tests\fixtures\verify_m1_db.mjs' $db 2>&1 | Out-String)
Check ($LASTEXITCODE -eq 0 -and $vout -match 'M1_DB_OK') 'M1 DB verifier'

Write-Output '=== step 6a: hook fail-open when daemon unavailable ==='
$noneKey = $key + '-none'
$env:CONTEXT_MODE_DATA_DIR = (Join-Path $root '_build\m1-gate-none')
$env:CONTEXT_MOON_IPC_KEY = $noneKey
$env:CONTEXT_MOON_NO_AUTOSTART = '1'
$foErr = Join-Path $logs 'fail-none.err'
$fo = ((Get-Content -Raw 'tests\fixtures\hook-posttooluse.json') | & $exe hook --agent claude-code 2>$foErr | Out-String)
Check ($LASTEXITCODE -eq 0 -and $fo.Trim().Length -eq 0) 'fail-open when daemon unavailable'

Write-Output '=== step 6b: hook fail-open when project DB cannot be opened ==='
$failData = Join-Path $root '_build\m1-gate-fail'
if (Test-Path $failData) { Remove-Item -Recurse -Force $failData }
New-Item -ItemType Directory -Force -Path $failData | Out-Null
Set-Content -Path (Join-Path $failData 'projects') -Value 'blocking file' -Encoding ascii
$env:CONTEXT_MODE_DATA_DIR = $failData
$env:CONTEXT_MOON_IPC_KEY = ($key + '-fail')
$env:CONTEXT_MOON_NO_AUTOSTART = '0'
$fo2Err = Join-Path $logs 'fail-write.err'
$fo2 = ((Get-Content -Raw 'tests\fixtures\hook-posttooluse.json') | & $exe hook --agent claude-code 2>$fo2Err | Out-String)
Check ($LASTEXITCODE -eq 0 -and $fo2.Trim().Length -eq 0) 'fail-open when DB open/write fails'
Start-Sleep -Milliseconds 500
& $rpc shutdown *> $null

Write-Output '=== step 7: shutdown main daemon, restart, data persists ==='
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = $key
$env:CONTEXT_MOON_SESSION_ID = 'hook-session'
$env:CONTEXT_MOON_NO_AUTOSTART = '0'
$so = (& $rpc shutdown 2>&1 | Out-String)
Check ($so -match 'shutdown') 'shutdown rpc accepted'
$p.WaitForExit(8000) | Out-Null; $p.Refresh()
Check ($p.HasExited -and $p.ExitCode -eq 0) 'daemon exited cleanly'
$restartOut = ((Get-Content -Raw 'tests\fixtures\mcp-m1-restart.jsonl') | & $exe mcp 2>$null | Out-String)
Check ($restartOut -match 'portermarker' -and $restartOut -match 'hook fixture line') 'index persists after restart (autostart)'
& $rpc shutdown *> $null

Write-Output 'M1_GATE_OK'