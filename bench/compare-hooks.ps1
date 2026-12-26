param(
  [int]$Warmup = 3,
  [int]$Samples = 12
)
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$dir = Join-Path $root ('_build\bench-hooks-' + $PID)
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$official = Join-Path $root '_build\bench-official\node_modules\context-mode\cli.mjs'
if (-not (Test-Path $official)) { Write-Error 'official context-mode not installed. Run: npm install --prefix _build/bench-official context-mode@2.2.25'; exit 1 }
$nodeExe = (& node -p 'process.execPath')
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Write-Error 'build failed'; exit 1 }
$lines = 1..2500 | ForEach-Object { 'benchpayloadtoken line ' + $_ + ' shared context payload for benchmark operation' }
$obj = @{ hook_event_name = 'PostToolUse'; session_id = 'bench-hook-session'; cwd = $root; tool_name = 'Bash'; tool_input = @{ command = 'cat benchpayloadtoken'; description = 'Show benchpayloadtoken lines' }; tool_response = @{ stdout = ($lines -join "`n"); stderr = ''; interrupted = $false }; tool_use_id = 'toolu_bench' }
$payload = Join-Path $dir 'payload.json'
[IO.File]::WriteAllText($payload, ($obj | ConvertTo-Json -Compress -Depth 20), [Text.UTF8Encoding]::new($false))
function Run-One([string]$file, [string[]]$argv, [string]$outFile, [string]$errFile) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $p = Start-Process -FilePath $file -ArgumentList $argv -WorkingDirectory $root -RedirectStandardInput $payload -RedirectStandardOutput $outFile -RedirectStandardError $errFile -PassThru -NoNewWindow
  $peak = 0
  while (-not $p.HasExited) { $p.Refresh(); if ($p.PeakWorkingSet64 -gt $peak) { $peak = $p.PeakWorkingSet64 }; Start-Sleep -Milliseconds 3 }
  $p.WaitForExit(); $sw.Stop()
  $text = if (Test-Path $outFile) { Get-Content $outFile -Raw } else { '' }
  if ($text -notmatch 'hookSpecificOutput') { throw 'hook produced no hookSpecificOutput' }
  return [pscustomobject]@{ ms = $sw.Elapsed.TotalMilliseconds; peakMB = [math]::Round($peak / 1MB, 2) }
}
function Median($xs) { $s = @($xs | Sort-Object); if ($s.Count -eq 0) { return 0 }; return $s[[int](($s.Count - 1) * 0.5)] }
function Stats($xs) { $s = @($xs | Sort-Object); return [pscustomobject]@{ n = $s.Count; p50 = [math]::Round($s[[int](($s.Count - 1) * 0.5)], 1); p95 = [math]::Round($s[[int](($s.Count - 1) * 0.95)], 1); mean = [math]::Round(($s | Measure-Object -Average).Average, 1) } }
$result = @()

$data = Join-Path $dir 'moon-data'
$env:CONTEXT_MODE_DATA_DIR = $data
$env:CONTEXT_MOON_IPC_KEY = 'bench-hooks-' + $PID
$env:CONTEXT_MOON_IDLE_MS = '600000'
$daemon = Start-Process -FilePath $exe -ArgumentList @('daemon') -WorkingDirectory $root -RedirectStandardOutput (Join-Path $dir 'moon-daemon.out') -RedirectStandardError (Join-Path $dir 'moon-daemon.err') -PassThru -NoNewWindow
Start-Sleep -Milliseconds 400
for ($i = 0; $i -lt $Warmup; $i++) { Run-One $exe @('hook','--agent','claude-code') (Join-Path $dir 'moon-warm.out') (Join-Path $dir 'moon-warm.err') | Out-Null }
$dproc = Get-Process -Id $daemon.Id -ErrorAction SilentlyContinue
$daemonWS = if ($dproc) { [math]::Round($dproc.WorkingSet64 / 1MB, 2) } else { 0 }
$moonRows = @(); for ($i = 0; $i -lt $Samples; $i++) { $moonRows += Run-One $exe @('hook','--agent','claude-code') (Join-Path $dir 'moon.out') (Join-Path $dir 'moon.err') }
$moonPeak = Median ($moonRows | ForEach-Object peakMB)
$result += [pscustomobject]@{ engine = 'context-moon'; payloadBytes = (Get-Item $payload).Length; latency = (Stats ($moonRows | ForEach-Object ms)); cliPeakMB = [math]::Round($moonPeak, 2); daemonRssMB = $daemonWS; totalMemMB = [math]::Round($moonPeak + $daemonWS, 2) }
Stop-Process -Id $daemon.Id -Force -ErrorAction SilentlyContinue

$data2 = Join-Path $dir 'official-data'
$env:CONTEXT_MODE_DATA_DIR = $data2
for ($i = 0; $i -lt $Warmup; $i++) { Run-One $nodeExe @($official,'hook','--agent','claude-code') (Join-Path $dir 'official-warm.out') (Join-Path $dir 'official-warm.err') | Out-Null }
$offRows = @(); for ($i = 0; $i -lt $Samples; $i++) { $offRows += Run-One $nodeExe @($official,'hook','--agent','claude-code') (Join-Path $dir 'official.out') (Join-Path $dir 'official.err') }
$offPeak = Median ($offRows | ForEach-Object peakMB)
$result += [pscustomobject]@{ engine = 'official'; payloadBytes = (Get-Item $payload).Length; latency = (Stats ($offRows | ForEach-Object ms)); cliPeakMB = [math]::Round($offPeak, 2); daemonRssMB = 0; totalMemMB = [math]::Round($offPeak, 2) }

$result | ConvertTo-Json -Depth 6