#requires -Version 5.1
# Gate for M0 task 4: Windows named-pipe IPC + single-instance lock + concurrent clients.
# Run from anywhere: powershell -ExecutionPolicy Bypass -File spike\ipc_probe\gate.ps1
param(
  [string]$Key = "gate",
  [switch]$SkipBuild
)

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = (Resolve-Path (Join-Path $here "..\..")).Path
$exe = Join-Path $repo "_build\native\debug\build\spike\ipc_probe\ipc_probe.exe"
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
function Start-Server([string]$name) {
  $out = Join-Path $runDir "$name.out"
  $err = Join-Path $runDir "$name.err"
  Remove-Item -Force -ErrorAction SilentlyContinue $out, $err
  $p = Start-Process -FilePath $exe -ArgumentList @("server") -RedirectStandardOutput $out -RedirectStandardError $err -PassThru -WindowStyle Hidden
  # Cache the process handle so ExitCode stays readable after the process exits.
  $null = $p.Handle
  $script:started += $p
  if (-not (Wait-ForText $out "LISTENING")) {
    $o = Get-Content -Raw -ErrorAction SilentlyContinue $out
    $e = Get-Content -Raw -ErrorAction SilentlyContinue $err
    throw "server $name did not reach LISTENING. out=[$o] err=[$e]"
  }
  return @{ proc = $p; out = $out; err = $err }
}
function Invoke-Exe([string]$argline) {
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
function Invoke-Build {
  # Capture via ProcessStartInfo so moon's stderr progress lines do not become
  # PowerShell error records under $ErrorActionPreference = "Stop".
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = "moon"
  $psi.Arguments = "build --target native"
  $psi.WorkingDirectory = $repo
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
    $build = Invoke-Build
    Write-Output ($build.out.TrimEnd())
    if ($build.code -ne 0) { throw "moon build failed" }
  }
  if (-not (Test-Path $exe)) { throw "missing executable: $exe" }

  # Clean any leftover server for this test key.
  $null = Invoke-Exe "shutdown"

  Step "step 1: start server A (lock + named pipe)"
  $sA = Start-Server "serverA"
  Start-Sleep -Milliseconds 150
  Info "serverA pid=$($sA.proc.Id)"
  Show "serverA.out" (Get-Content -Raw $sA.out)
  Assert (-not $sA.proc.HasExited) "server A is running"

  Step "step 2: first client"
  $c1 = Invoke-Exe "client c1"
  Show "client c1" ($c1.out + $c1.err)
  Info "exit=$($c1.code)"
  Assert ($c1.code -eq 0 -and $c1.out -match "CLIENT_OK nonce=c1 r1=\[pong c1-1\] r2=\[pong c1-2\]") "client c1 round-trips both pings"

  Step "step 3: two concurrent clients"
  $outA = Join-Path $runDir "clientA.out"
  $errA = Join-Path $runDir "clientA.err"
  Remove-Item -Force -ErrorAction SilentlyContinue $outA, $errA
  # client a holds its connection open for 1500ms between ping a-1 and ping a-2.
  $pa = Start-Process -FilePath $exe -ArgumentList @("client", "a", "1500") -RedirectStandardOutput $outA -RedirectStandardError $errA -PassThru -WindowStyle Hidden
  $null = $pa.Handle
  Start-Sleep -Milliseconds 350
  $pa.Refresh()
  $aliveBefore = -not $pa.HasExited
  $cb = Invoke-Exe "client b"
  $pa.Refresh()
  $aliveAfter = -not $pa.HasExited
  $pa.WaitForExit()
  $outatext = Get-Content -Raw $outA
  Show "client b" ($cb.out + $cb.err)
  Info "exit=$($cb.code)"
  Show "client a" $outatext
  Info "exit=$($pa.ExitCode)"
  Assert $aliveBefore "client a still running before client b starts"
  Assert $aliveAfter "client b finished while client a still held its connection"
  Assert ($cb.code -eq 0 -and $cb.out -match "CLIENT_OK nonce=b r1=\[pong b-1\] r2=\[pong b-2\]") "client b got its own responses"
  Assert ($pa.ExitCode -eq 0 -and $outatext -match "CLIENT_OK nonce=a r1=\[pong a-1\] r2=\[pong a-2\]") "client a got its own responses after the hold"
  $log = Get-Content -Raw $sA.out
  $iA1 = $log.IndexOf("RECV ping a-1")
  $iB1 = $log.IndexOf("RECV ping b-1")
  $iB2 = $log.IndexOf("RECV ping b-2")
  $iA2 = $log.IndexOf("RECV ping a-2")
  Assert ($iA1 -ge 0 -and $iB1 -gt $iA1 -and $iA2 -gt $iB2) "server log shows client b fully served between a-1 and a-2 (true overlap)"

  Step "step 4: second server is refused"
  $s2 = Invoke-Exe "server"
  Show "second server" ($s2.out + $s2.err)
  Info "exit=$($s2.code)"
  Assert ($s2.code -ne 0 -and $s2.out -match "SERVER_REFUSED reason=already-running") "second server refused with non-zero exit code"
  $c2 = Invoke-Exe "client c2"
  Show "client c2" $c2.out
  Assert ($c2.code -eq 0 -and $c2.out -match "CLIENT_OK nonce=c2") "original server still answers after refusal (no endpoint takeover)"
  Assert (-not $sA.proc.HasExited) "server A still owns the endpoint"

  Step "step 5: graceful shutdown and cleanup"
  $sd = Invoke-Exe "shutdown"
  Show "shutdown" ($sd.out + $sd.err)
  Assert ($sd.code -eq 0 -and $sd.out -match "SHUTDOWN_OK") "shutdown request accepted"
  $sA.proc.WaitForExit(5000) | Out-Null
  $sA.proc.Refresh()
  Show "serverA.out (final)" (Get-Content -Raw $sA.out)
  Assert ($sA.proc.HasExited -and $sA.proc.ExitCode -eq 0) "server A exited 0"
  $finalA = Get-Content -Raw $sA.out
  Assert ($finalA -match "SERVER_STOPPED") "server A reported SERVER_STOPPED"
  $c3 = Invoke-Exe "client c3"
  Show "client c3 after shutdown" ($c3.out + $c3.err)
  Info "exit=$($c3.code)"
  Assert ($c3.code -ne 0 -and $c3.out -match "CLIENT_FAIL nonce=c3 stage=connect") "endpoint is gone after shutdown"

  Step "step 6: restart succeeds after clean exit"
  $sC = Start-Server "serverC"
  Show "serverC.out" (Get-Content -Raw $sC.out)
  $c4 = Invoke-Exe "client c4"
  Show "client c4" $c4.out
  Info "exit=$($c4.code)"
  Assert ($c4.code -eq 0 -and $c4.out -match "CLIENT_OK nonce=c4") "restarted server accepts a client"
  $sd2 = Invoke-Exe "shutdown"
  $sC.proc.WaitForExit(5000) | Out-Null
  $sC.proc.Refresh()
  Assert ($sd2.code -eq 0 -and $sC.proc.HasExited -and $sC.proc.ExitCode -eq 0) "restarted server exits cleanly"

  Step "step 7 (bonus): crash cleanup (kill server) and restart"
  $sD = Start-Server "serverD"
  Stop-Process -Id $sD.proc.Id -Force
  $sD.proc.WaitForExit(5000) | Out-Null
  Start-Sleep -Milliseconds 200
  $sE = Start-Server "serverE"
  Show "serverE.out" (Get-Content -Raw $sE.out)
  $c5 = Invoke-Exe "client c5"
  Show "client c5" $c5.out
  Assert ($c5.code -eq 0 -and $c5.out -match "CLIENT_OK nonce=c5") "server restart works after a forced kill (OS released pipe + mutex)"
  $sd3 = Invoke-Exe "shutdown"
  $sE.proc.WaitForExit(5000) | Out-Null
  $sE.proc.Refresh()
  Assert ($sd3.code -eq 0 -and $sE.proc.HasExited -and $sE.proc.ExitCode -eq 0) "server E exits cleanly"
} finally {
  Stop-AllServers
}

Write-Output ""
if ($script:failures -eq 0) { Write-Output "GATE_OK (key=$Key)" }
else { Write-Output "GATE_FAILED failures=$($script:failures)"; exit 1 }
