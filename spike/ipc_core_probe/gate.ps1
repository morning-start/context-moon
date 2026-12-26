#requires -Version 5.1
# Gate for M1 task 3: core/ipc (Windows named-pipe transport).
# Run from anywhere: powershell -NoProfile -ExecutionPolicy Bypass -File spike\ipc_core_probe\gate.ps1
#
# A) listener + two sequential clients (line round-trip incl. a >64KB line and UTF-8)
# B) second listener refused by the mutex (and by FILE_FLAG_FIRST_PIPE_INSTANCE)
# C) listener accepts the next connection after the first client disconnected
# D) endpoint is gone after close; a restarted server reuses it; mutex is released
# E) ensure_dir creates nested directories
# F) bonus: spawn_detached launches a detached child and quote_arg keeps spaces intact
param(
  [string]$Key = ("core-gate-" + $PID),
  [switch]$SkipBuild
)

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = (Resolve-Path (Join-Path $here "..\..")).Path
$exe = Join-Path $repo "_build\native\debug\build\spike\ipc_core_probe\ipc_core_probe.exe"
$runDir = Join-Path $here ".run"
New-Item -ItemType Directory -Force -Path $runDir | Out-Null
$env:CONTEXT_MOON_IPC_KEY = $Key
$script:failures = 0
$script:started = @()

function Step([string]$msg) { Write-Output ""; Write-Output "=== $msg ===" }
function Info([string]$msg) { Write-Output $msg }
function Assert([bool]$cond, [string]$msg) {
  if ($cond) { Write-Output "PASS: $msg" }
  else { Write-Output "FAIL: $msg"; $script:failures++ }
}
function Show([string]$label, [string]$text) {
  Write-Output "--- $label ---"
  Write-Output ($text.TrimEnd())
}
function Wait-ForText([string]$path, [string]$pattern, [int]$timeoutMs = 10000) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
    if (Test-Path $path) {
      $t = Get-Content -Raw -ErrorAction SilentlyContinue $path
      if ($t -and $t -match $pattern) { return $true }
    }
    Start-Sleep -Milliseconds 50
  }
  return $false
}
function Wait-ForPath([string]$path, [int]$timeoutMs = 10000) {
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
    if (Test-Path -LiteralPath $path -PathType Container) { return $true }
    Start-Sleep -Milliseconds 100
  }
  return $false
}
function Start-Probe([string]$name, [string]$argline) {
  $out = Join-Path $runDir "$name.out"
  $err = Join-Path $runDir "$name.err"
  Remove-Item -Force -ErrorAction SilentlyContinue $out, $err
  $p = Start-Process -FilePath $exe -ArgumentList $argline -RedirectStandardOutput $out -RedirectStandardError $err -PassThru -WindowStyle Hidden
  $null = $p.Handle
  $script:started += $p
  return @{ proc = $p; out = $out; err = $err; name = $name }
}
function Invoke-Probe([string]$argline) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $exe
  $psi.Arguments = $argline
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.CreateNoWindow = $true
  $p = [System.Diagnostics.Process]::Start($psi)
  $stdout = $p.StandardOutput.ReadToEnd()
  $stderr = $p.StandardError.ReadToEnd()
  $p.WaitForExit()
  return @{ code = $p.ExitCode; out = $stdout; err = $stderr }
}
function Invoke-Tool([string]$file, [string]$argline, [string]$workdir) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $file
  $psi.Arguments = $argline
  $psi.WorkingDirectory = $workdir
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.CreateNoWindow = $true
  $p = [System.Diagnostics.Process]::Start($psi)
  $so = $p.StandardOutput.ReadToEnd()
  $se = $p.StandardError.ReadToEnd()
  $p.WaitForExit()
  return @{ code = $p.ExitCode; out = ($so + $se) }
}
function Stop-AllServers {
  foreach ($p in $script:started) {
    try { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } } catch {}
  }
}

try {
  if (-not $SkipBuild) {
    Step "build"
    $build = Invoke-Tool "moon" "build --target native spike/ipc_core_probe" $repo
    Write-Output ($build.out.TrimEnd())
    if ($build.code -ne 0) { throw "moon build failed" }
  }
  if (-not (Test-Path $exe)) { throw "missing executable: $exe" }

  Step "step 0: endpoint names (SID-derived, key from CONTEXT_MOON_IPC_KEY)"
  $nm = Invoke-Probe "names"
  Show "names" ($nm.out + $nm.err)
  Assert ($nm.code -eq 0 -and $nm.out.Contains("KEY=" + $Key)) "names() uses CONTEXT_MOON_IPC_KEY"
  Assert ($nm.out.Contains('PIPE=\\.\pipe\context-moon-S-1-')) "pipe name is \\.\pipe\context-moon-<SID>-<key>"
  Assert ($nm.out.Contains('MUTEX=Local\context-moon-S-1-')) "mutex name is Local\context-moon-<SID>-<key>-singleton"

  Step "step A: server listens; client one round-trips small + long + empty lines"
  $sA = Start-Probe "serverA" "serve 2"
  if (-not (Wait-ForText $sA.out "LISTENING")) {
    $o = Get-Content -Raw -ErrorAction SilentlyContinue $sA.out
    $e = Get-Content -Raw -ErrorAction SilentlyContinue $sA.err
    throw "server A did not reach LISTENING. out=[$o] err=[$e]"
  }
  Show "serverA.out (start)" (Get-Content -Raw $sA.out)
  $c1 = Invoke-Probe "client one"
  Show "client one" ($c1.out + $c1.err)
  Info "exit=$($c1.code)"
  Assert ($c1.code -eq 0 -and $c1.out -match "CLIENT_OK tag=one lines=3 small_bytes=\d+ long_bytes=\d+") "client one round-trips 3 lines (small UTF-8 + long + empty)"
  $m1 = [regex]::Match($c1.out, "long_bytes=(\d+)")
  Assert ($m1.Success -and [int]$m1.Groups[1].Value -gt 8192) "client one long line is > 8KB"
  Assert ($m1.Success -and [int]$m1.Groups[1].Value -gt 65536) "client one long line exceeds the 64KB pipe buffer (crosses multiple reads)"
  Assert ((Get-Content -Raw $sA.out) -match "ACCEPTED conn=1") "server accepted connection 1"
  if (-not (Wait-ForText $sA.out "EOF conn=1")) { throw "server did not observe EOF on connection 1" }
  if (-not (Wait-ForText $sA.out "ACCEPTING conn=2")) { throw "server did not advance to connection 2" }

  Step "step B: second instance refused (mutex); raw listen refused (first-pipe-instance flag)"
  $ref = Invoke-Probe "refuse"
  Show "second server (mutex)" ($ref.out + $ref.err)
  Info "exit=$($ref.code)"
  Assert ($ref.code -eq 2 -and $ref.out -match "SERVER_REFUSED") "second instance refused by mutex with exit code 2"
  $raw = Invoke-Probe "listen-raw"
  Show "raw listen" ($raw.out + $raw.err)
  Info "exit=$($raw.code)"
  Assert ($raw.code -eq 0 -and $raw.out -match "LISTEN_RAW_REFUSED") "raw second listen is refused by FILE_FLAG_FIRST_PIPE_INSTANCE"
  $sA.proc.Refresh()
  Assert (-not $sA.proc.HasExited) "server A still running after both refusals"

  Step "step C: listener accepts the next client after the first disconnected"
  $c2 = Invoke-Probe "client two"
  Show "client two" ($c2.out + $c2.err)
  Info "exit=$($c2.code)"
  Assert ($c2.code -eq 0 -and $c2.out -match "CLIENT_OK tag=two lines=3 small_bytes=\d+ long_bytes=\d+") "client two round-trips on the same listener after client one disconnected"
  $sA.proc.WaitForExit(10000) | Out-Null
  $sA.proc.Refresh()
  $logA = [string](Get-Content -Raw $sA.out)
  Show "serverA.out (final)" $logA
  Assert ($sA.proc.HasExited -and $sA.proc.ExitCode -eq 0) "server A exited 0 after serving two connections"
  $iEof1 = $logA.IndexOf("EOF conn=1")
  $iAcc2 = $logA.IndexOf("ACCEPTING conn=2")
  $iAcc2b = $logA.IndexOf("ACCEPTED conn=2")
  $iEof2 = $logA.IndexOf("EOF conn=2")
  Assert ($iEof1 -ge 0 -and $iAcc2 -gt $iEof1 -and $iAcc2b -gt $iAcc2 -and $iEof2 -gt $iAcc2b) "server log order: EOF 1 -> ACCEPTING 2 -> ACCEPTED 2 -> EOF 2"
  Assert ($logA -match "SERVER_DONE") "server A reported SERVER_DONE"

  Step "step D: endpoint gone after close; restart reuses the same endpoint"
  $cf = Invoke-Probe "connect-fail"
  Show "connect-fail" ($cf.out + $cf.err)
  Assert ($cf.code -eq 0 -and $cf.out -match "CONNECT_REFUSED_OK") "client connect fails when no server is listening"
  $sD = Start-Probe "serverD" "serve 1"
  if (-not (Wait-ForText $sD.out "LISTENING")) { throw "restarted server did not reach LISTENING" }
  $c3 = Invoke-Probe "client three"
  Show "client three" ($c3.out + $c3.err)
  Info "exit=$($c3.code)"
  Assert ($c3.code -eq 0 -and $c3.out -match "CLIENT_OK tag=three") "restarted server accepts a client on the same pipe (mutex released, endpoint reusable)"
  $sD.proc.WaitForExit(10000) | Out-Null
  $sD.proc.Refresh()
  Assert ($sD.proc.HasExited -and $sD.proc.ExitCode -eq 0) "restarted server exited 0"
  Assert ((Get-Content -Raw $sD.out) -match "SERVER_DONE") "restarted server reported SERVER_DONE"

  Step "step E: ensure_dir creates nested directories"
  $nested = Join-Path $runDir "nested\a\b\c"
  if (Test-Path -LiteralPath $nested) { Remove-Item -Recurse -Force -LiteralPath $nested }
  $mk = Invoke-Probe ('mkdir "' + $nested + '"')
  Show "mkdir" ($mk.out + $mk.err)
  Info "exit=$($mk.code)"
  Assert ($mk.code -eq 0 -and $mk.out -match "MKDIR_OK") "ensure_dir reports success"
  Assert (Test-Path -LiteralPath $nested -PathType Container) "nested directory exists on disk"

  Step "step F (bonus): spawn_detached + quote_arg (marker path contains spaces)"
  $marker = Join-Path $runDir "spawn marker\dir with space"
  if (Test-Path -LiteralPath $marker) { Remove-Item -Recurse -Force -LiteralPath $marker }
  $sp = Invoke-Probe ('spawn "' + $exe + '" "' + $marker + '"')
  Show "spawn" ($sp.out + $sp.err)
  Info "exit=$($sp.code)"
  Assert ($sp.code -eq 0 -and $sp.out -match "SPAWN_OK rc=0") "spawn_detached returned 0"
  Assert (Wait-ForPath $marker 10000) "detached child created the marker directory (quoted argument with spaces survived)"
} finally {
  Stop-AllServers
}

Write-Output ""
if ($script:failures -eq 0) { Write-Output "GATE_OK (key=$Key)" }
else { Write-Output "GATE_FAILED failures=$($script:failures)"; exit 1 }
