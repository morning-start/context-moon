$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$rpc = Join-Path $root '_build\native\debug\build\spike\rpc_probe\rpc_probe.exe'
function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); try { & $rpc shutdown *> $null } catch {}; exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }
function Tool([string]$name, [string]$session, $arguments) {
  $json = $arguments | ConvertTo-Json -Compress -Depth 8
  $out = ($json | & $exe tool --agent dsh --name $name --session $session --cwd $root 2>$null | Out-String).Trim()
  if (-not $out) { Fail ('empty tool output: ' + $name) }
  try { return ($out | ConvertFrom-Json) } catch { Fail ('invalid tool JSON: ' + $name + ' ' + $out) }
}
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }
$data = Join-Path $root ('_build\m4exec-data-' + $PID)
if (Test-Path $data) { Remove-Item -Recurse -Force $data }
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = 'm4exec-' + $PID
$env:CONTEXT_MOON_IDLE_MS = '5000'

Write-Output '=== tools/list ==='
$listOut = (& $exe tools --agent dsh 2>$null | Out-String)
$list = $listOut | ConvertFrom-Json
$toolNames = @($list.tools | ForEach-Object { $_.name })
Check ($toolNames -contains 'ctx_execute' -and $toolNames -contains 'ctx_batch') 'tools/list exposes ctx_execute and ctx_batch'
$execDef = $list.tools | Where-Object { $_.name -eq 'ctx_execute' }
$batchDef = $list.tools | Where-Object { $_.name -eq 'ctx_batch' }
Check ($execDef.inputSchema.required -contains 'language' -and $execDef.inputSchema.required -contains 'code') 'ctx_execute schema requires language and code'
Check ($batchDef.inputSchema.required -contains 'commands' -and $batchDef.inputSchema.required -contains 'queries') 'ctx_batch schema requires commands and queries'

Write-Output '=== ctx_execute languages ==='
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'shell'; code = 'echo m4-shell-ok' }
Check ((-not $r.isError) -and $r.text -match 'm4-shell-ok') 'shell command returns output'
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'powershell'; code = "Write-Output 'm4-ps-ok'" }
Check ((-not $r.isError) -and $r.text -match 'm4-ps-ok') 'powershell returns output'
if (Get-Command node -ErrorAction SilentlyContinue) {
  $r = Tool 'ctx_execute' 'm4-session' @{ language = 'javascript'; code = "console.log('m4-js-ok', 1 + 1)" }
  Check ((-not $r.isError) -and $r.text -match 'm4-js-ok 2') 'javascript returns output'
}

Write-Output '=== exit status, summary, timeout, env, file ==='
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'powershell'; code = "Write-Output 'before-exit'; Write-Error 'm4-stderr' -ErrorAction SilentlyContinue; exit 3" }
Check ($r.isError -eq $true -and $r.text -match 'exit 3' -and $r.text -match 'before-exit') 'nonzero exit is an error with status header'
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'powershell'; code = "Write-Output 'm4-summary-body'"; summary = $true }
Check ((-not $r.isError) -and $r.text -match '^exit 0' -and $r.text -match '```powershell' -and $r.text -match 'm4-summary-body') 'summary includes status and code echo'

$marker = Join-Path $root '_build\m4-timeout-marker.txt'
Remove-Item $marker -ErrorAction SilentlyContinue
$markerSh = $marker.Replace('\', '/')
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'shell'; code = "(sleep 1; echo child > '$markerSh') & sleep 5"; timeoutMs = 300 }
Check ($r.isError -eq $true -and $r.text -match 'Timed out after 300 ms') 'timeout returns an explicit error'
Start-Sleep -Milliseconds 1500
Check (-not (Test-Path $marker)) 'timeout kills the whole process tree'

$oldNodeOptions = $env:NODE_OPTIONS
$env:NODE_OPTIONS = '--inspect'
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'shell'; code = 'echo "opts=${NODE_OPTIONS:-unset} file=$CTX_FILE"'; file = 'README.md' }
if ($null -eq $oldNodeOptions) { Remove-Item Env:NODE_OPTIONS -ErrorAction SilentlyContinue } else { $env:NODE_OPTIONS = $oldNodeOptions }
Check ((-not $r.isError) -and $r.text -match 'opts=unset') 'NODE_OPTIONS is stripped from the child env'
Check ($r.text -match 'file=.*README.md') 'file is exposed through CTX_FILE'

Write-Output '=== large output indexing and retrieval ==='
$code = 'seq 1 12000 | sed "s/^/m4intent /"'
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'shell'; code = $code; intent = '11999' }
$label = 'ctx_execute:' + $code
Check ((-not $r.isError) -and $r.text -match 'exit 0' -and $r.text -match 'm4intent 11999' -and $r.text -match 'ctx_search\(') 'large intent output is bounded and selected'
Check ($r.text.Length -le 16384) 'ctx_execute response stays within OUTPUT_CAP'
$s = Tool 'ctx_search' 'm4-session' @{ queries = @('11999'); source = $label; scope = 'session' }
Check ((-not $s.isError) -and $s.text -match 'm4intent \[11999\]') 'ctx_search filters by execute source label'
$s = Tool 'ctx_search' 'm4-session' @{ queries = @(''); source = $label; scope = 'session' }
Check ((-not $s.isError) -and $s.text -match 'm4intent 12000') 'empty query plus source returns stored tail lines'

$tailCode = 'seq 1 12000 | sed "s/^/m4tail /"'
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'shell'; code = $tailCode }
Check ((-not $r.isError) -and $r.text -match 'exit 0' -and $r.text -match 'm4tail 12000' -and $r.text -match 'ctx_search\(') 'large output without intent returns tail plus search pointer'
Check ($r.text.Length -le 16384) 'large tail response stays within OUTPUT_CAP'

Write-Output '=== background ==='
$bgFile = Join-Path $root '_build\m4-bg-done.txt'
Remove-Item $bgFile -ErrorAction SilentlyContinue
$beforeBgTmp = @(Get-ChildItem $env:TEMP -Filter 'cm-exec-*.ps1' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
$bgFileSh = $bgFile.Replace('\', '/')
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'powershell'; code = "Start-Sleep -Milliseconds 300; Set-Content -Path '$bgFileSh' -Value done"; background = $true }
Check ((-not $r.isError) -and $r.text -match '^started in background, pid \d+$') 'background returns a pid'
$deadline = (Get-Date).AddSeconds(10)
while (-not (Test-Path $bgFile) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
Check (Test-Path $bgFile) 'background command keeps running after the tool returns'
Start-Sleep -Milliseconds 800
$afterBgTmp = @(Get-ChildItem $env:TEMP -Filter 'cm-exec-*.ps1' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
Check (@($afterBgTmp | Where-Object { $_ -notin $beforeBgTmp }).Count -eq 0) 'background script temp file is cleaned up'

Write-Output '=== ctx_batch ==='
$r = Tool 'ctx_batch' 'm4-session' @{ commands = @('echo alpha-m4', 'echo beta-m4'); queries = @('alpha-m4', 'beta-m4') }
Check ((-not $r.isError) -and $r.text -match '## alpha-m4' -and $r.text -match 'alpha-m4' -and $r.text -match '## beta-m4' -and $r.text -match 'beta-m4') 'batch answers queries over small output'

$r = Tool 'ctx_batch' 'm4-session' @{ commands = @('echo before-fail; exit 2', 'echo after-fail'); queries = @('after-fail') }
Check ((-not $r.isError) -and $r.text -match 'exit 2' -and $r.text -match 'after-fail') 'batch records command failures without tool error'

$r = Tool 'ctx_batch' 'm4-session' @{ commands = @('seq 1 12000 | sed "s/^/m4batch /"'); queries = @('11999') }
Check ((-not $r.isError) -and $r.text -match '## 11999' -and $r.text -match 'm4batch 11999' -and $r.text -match 'more: ctx_search') 'batch indexes large output and returns a search pointer'

Write-Output '=== validation errors ==='
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'shell'; code = 'echo x'; bogus = 1 }
Check ($r.isError -eq $true -and $r.text -match "unknown argument 'bogus'") 'unknown ctx_execute field is rejected'
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'no-such-runtime-m4'; code = 'x' }
Check ($r.isError -eq $true -and $r.text -match 'Invalid argument language') 'unknown language is rejected'
$r = Tool 'ctx_execute' 'm4-session' @{ language = 'shell'; code = 'echo x'; timeoutMs = 0 }
Check ($r.isError -eq $true -and $r.text -match 'timeoutMs') 'non-positive timeout is rejected'
$r = Tool 'ctx_batch' 'm4-session' @{ commands = @('echo x'); queries = @() }
Check ($r.isError -eq $true -and $r.text -match 'queries') 'empty batch queries are rejected'

Write-Output '=== daemon responsiveness while executing ==='
$longIn = Join-Path $data 'm4-long-in.json'
$longOut = Join-Path $data 'm4-long-out.json'
[IO.File]::WriteAllText($longIn, (@{ language = 'shell'; code = 'sleep 3; echo m4-long-done' } | ConvertTo-Json -Compress))
$longProc = Start-Process -FilePath $exe -ArgumentList @('tool', '--agent', 'dsh', '--name', 'ctx_execute', '--session', 'm4-session', '--cwd', $root) -RedirectStandardInput $longIn -RedirectStandardOutput $longOut -NoNewWindow -PassThru
Start-Sleep -Milliseconds 400
$sw = [Diagnostics.Stopwatch]::StartNew()
$stats = Tool 'ctx_stats' 'm4-session' @{}
$statsMs = $sw.ElapsedMilliseconds
$stillRunning = -not $longProc.HasExited
$longProc.WaitForExit(10000) | Out-Null
$longText = if (Test-Path $longOut) { Get-Content $longOut -Raw } else { '' }
Check ($stillRunning -and $statsMs -lt 1500 -and (-not $stats.isError) -and $longText -match 'm4-long-done') 'daemon keeps serving while ctx_execute runs'
$statsAfter = Tool 'ctx_stats' 'm4-session' @{}
Check ((-not $statsAfter.isError) -and $statsAfter.text -match 'sandbox_bytes = [1-9]' -and $statsAfter.text -match 'saved_bytes = [1-9]') 'ctx_stats reflects execute and batch journal events'

Write-Output '=== DB checks ==='
$db = (Get-ChildItem (Join-Path $data 'projects') -Recurse -Filter context.db | Select-Object -First 1).FullName
$dbv = (& node 'tests\fixtures\verify_m4_exec.mjs' $db 2>&1 | Out-String)
Write-Output $dbv
Check ($LASTEXITCODE -eq 0 -and $dbv -match 'M4_EXEC_DB_OK') 'execute/batch side effects persisted'
& $rpc shutdown *> $null
Write-Output 'M4_EXEC_OK'
