$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$rpc = Join-Path $root '_build\native\debug\build\spike\rpc_probe\rpc_probe.exe'
$logs = Join-Path $root '_build\m2-completion-logs'
New-Item -ItemType Directory -Force -Path $logs | Out-Null
$script:daemonProc = $null
function Fail([string]$msg) {
  Write-Output ('FAIL: ' + $msg)
  if ($script:daemonProc -ne $null) { try { & $rpc shutdown *> $null } catch {}; try { if (-not $script:daemonProc.HasExited) { [void]$script:daemonProc.WaitForExit(3000) } } catch {}; try { if (-not $script:daemonProc.HasExited) { Stop-Process -Id $script:daemonProc.Id -Force -ErrorAction SilentlyContinue } } catch {} }
  exit 1
}
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }

Write-Output '=== build ==='
& moon build --target native *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }

$key = 'm2-completion-' + $PID
$data = Join-Path $root '_build\m2-completion'
if (Test-Path $data) { Remove-Item -Recurse -Force $data }
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = $key
$env:CONTEXT_MOON_SESSION_ID = 'mcp-session'
$env:CONTEXT_MOON_NO_AUTOSTART = '0'
$env:CONTEXT_MOON_IDLE_MS = '3000'

Write-Output '=== step 1: daemon, pool hits, owner marker ==='
$dout = Join-Path $logs 'daemon.out'; $derr = Join-Path $logs 'daemon.err'
$p = Start-Process -FilePath $exe -ArgumentList 'daemon' -PassThru -NoNewWindow -RedirectStandardOutput $dout -RedirectStandardError $derr
$h = $p.Handle; $script:daemonProc = $p
$hout = ''; $healthy = $false
for ($i = 0; $i -lt 50; $i++) { $hout = (& $rpc health 2>$null | Out-String); if ($hout -match '"ok":true') { $healthy = $true; break }; Start-Sleep -Milliseconds 150 }
Check $healthy 'daemon health (idle=3000ms)'
$adminOut = ((Get-Content -Raw 'tests\fixtures\mcp-m2-admin.jsonl') | & $exe mcp 2>$null | Out-String)
Check ($adminOut -match 'result = OK' -and $adminOut -match 'purged') 'MCP requests opened project'
$logPath = Join-Path $data 'context-moon\logs\daemon.log'
$logText = Get-Content -Raw $logPath -ErrorAction SilentlyContinue
Check ($logText -match 'store pool open') 'store pool opened once'
Check ($logText -match 'store pool hit') 'store pool reused cached store'
$ownerOut = (& node 'tests\fixtures\verify_owner_marker.mjs' (Join-Path $data 'projects') 2>&1 | Out-String)
Check ($LASTEXITCODE -eq 0 -and $ownerOut -match 'OWNER_MARKER_OK') 'owner marker is live and upstream-shaped'

Write-Output '=== step 2: idle exit then autostart ==='
$exited = $p.WaitForExit(9000)
if (-not $exited) { Fail 'daemon did not exit when idle' }
Check ($exited -and $p.ExitCode -eq 0) 'daemon exited after idle timeout'
$statsOut = ((Get-Content -Raw 'tests\fixtures\mcp-tool-stats.jsonl') | & $exe mcp 2>$null | Out-String)
Check ($statsOut -match 'context-moon stats') 'next request autostarts daemon'
$v2 = (& $rpc rawfile 'tests\fixtures\version-v2.json' | Out-String)
Check ($v2 -match 'UNSUPPORTED_VERSION') 'protocol v=2 rejected'
& $rpc shutdown *> $null

Write-Output '=== step 3: corrupt DB tool error + log ==='
$badData = Join-Path $root '_build\m2-corrupt'
if (Test-Path $badData) { Remove-Item -Recurse -Force $badData }
$badDir = Join-Path $badData 'projects\5cda1540e92d2396'
New-Item -ItemType Directory -Force -Path $badDir | Out-Null
Set-Content -Path (Join-Path $badDir 'context.db') -Value 'not a sqlite db' -Encoding ascii
$env:CONTEXT_MODE_DATA_DIR = $badData
$env:CONTEXT_MOON_IPC_KEY = ($key + '-corrupt')
$errOut = ((Get-Content -Raw 'tests\fixtures\mcp-tool-stats.jsonl') | & $exe mcp 2>$null | Out-String)
Check ($errOut -match '"isError":true' -and $errOut -match 'not a database') 'tool returns clear DB error'
$errLog = Get-Content -Raw (Join-Path $badData 'context-moon\logs\daemon.log') -ErrorAction SilentlyContinue
Check ($errLog -match 'request error') 'daemon logs request error'
& $rpc shutdown *> $null

Write-Output 'M2_COMPLETION_OK'