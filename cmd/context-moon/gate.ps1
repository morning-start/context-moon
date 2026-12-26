#requires -Version 5.1
# Gate for M0 task 7: one implementation, two executable names (context-moon / context-mode).
# Run from anywhere:
#   powershell -NoProfile -ExecutionPolicy Bypass -File cmd\context-moon\gate.ps1
param(
  [switch]$SkipBuild
)

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = (Resolve-Path (Join-Path $here "..\..")).Path
$outDir = Join-Path $repo "_build\native\debug\build\cmd\context-moon"
$exeMoon = Join-Path $outDir "context-moon.exe"
$exeMode = Join-Path $outDir "context-mode.exe"
$script:failures = 0

function Step([string]$msg) { Write-Output ""; Write-Output "=== $msg ===" }
function Assert([bool]$cond, [string]$msg) {
  if ($cond) { Write-Output "PASS: $msg" }
  else { Write-Output "FAIL: $msg"; $script:failures++ }
}
function Show([string]$label, [string]$text) {
  Write-Output "--- $label ---"
  if ($text.Length -eq 0) { Write-Output "<empty>" } else { Write-Output ($text.TrimEnd()) }
}
function Invoke-Build {
  # Capture via ProcessStartInfo so moon stderr progress lines do not become
  # PowerShell error records under $ErrorActionPreference = "Stop".
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = "moon"
  $psi.Arguments = "build --target native cmd/context-moon"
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
function Invoke-Exe([string]$path, [string[]]$Argv = @()) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $path
  $psi.Arguments = ($Argv -join " ")
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.CreateNoWindow = $true
  $p = [System.Diagnostics.Process]::Start($psi)
  $so = $p.StandardOutput.ReadToEnd()
  $se = $p.StandardError.ReadToEnd()
  $p.WaitForExit()
  return @{ code = $p.ExitCode; out = $so; err = $se }
}
function Run-Pair([string]$label, [string[]]$Argv) {
  $a = Invoke-Exe $exeMoon $Argv
  $b = Invoke-Exe $exeMode $Argv
  $shown = if ($Argv.Count -gt 0) { $Argv -join " " } else { "<no args>" }
  Step "$label : $shown"
  Show "context-moon.exe (exit=$($a.code))" ($a.out + $a.err)
  Show "context-mode.exe (exit=$($b.code))" ($b.out + $b.err)
  Assert ($a.code -eq $b.code) "exit codes match ($($a.code) vs $($b.code))"
  Assert ($a.out -ceq $b.out) "stdout identical"
  Assert ($a.err -ceq $b.err) "stderr identical"
  $script:pairA = $a
  $script:pairB = $b
}

try {
  if (-not $SkipBuild) {
    Step "build cmd/context-moon (native)"
    $build = Invoke-Build
    Write-Output ($build.out.TrimEnd())
    if ($build.code -ne 0) { throw "moon build failed" }
  }
  if (-not (Test-Path $exeMoon)) { throw "missing executable: $exeMoon" }

  Step "second name: copy context-moon.exe to context-mode.exe"
  Copy-Item -Force $exeMoon $exeMode
  $hashMoon = (Get-FileHash -Algorithm SHA256 $exeMoon).Hash
  $hashMode = (Get-FileHash -Algorithm SHA256 $exeMode).Hash
  Write-Output "context-moon.exe sha256=$hashMoon"
  Write-Output "context-mode.exe sha256=$hashMode"
  Assert ($hashMoon -eq $hashMode) "context-mode.exe is a byte-identical copy of context-moon.exe (one binary, two names)"

  Run-Pair "version" @("--version")
  $versionOut = $pairA.out
  Assert ($pairA.code -eq 0) "both names exit 0 for --version"
  Assert ($versionOut.Trim() -ceq "context-moon 0.1.0") "version output is the stable string context-moon 0.1.0"
  Assert ($pairA.err -eq "") "version writes nothing to stderr"

  Run-Pair "-v (short version)" @("-v")
  Assert ($pairA.code -eq 0 -and $pairA.out -ceq $versionOut) "-v behaves like --version"

  Run-Pair "version (command)" @("version")
  Assert ($pairA.code -eq 0 -and $pairA.out -ceq $versionOut) "version command behaves like --version"

  Run-Pair "help" @("--help")
  $helpOut = $pairA.out
  Assert ($pairA.code -eq 0) "both names exit 0 for --help"
  Assert ($helpOut.StartsWith("context-moon 0.1.0")) "help starts with the canonical name and version"
  Assert ($helpOut.Contains("usage: context-moon [command | option]")) "help prints usage"
  Assert ($helpOut.Contains("-h, --help") -and $helpOut.Contains("-v, --version")) "help lists -h/--help and -v/--version"
  Assert ($pairA.err -eq "") "help writes nothing to stderr"

  Run-Pair "-h (short help)" @("-h")
  Assert ($pairA.code -eq 0 -and $pairA.out -ceq $helpOut) "-h behaves like --help"

  Run-Pair "help (command)" @("help")
  Assert ($pairA.code -eq 0 -and $pairA.out -ceq $helpOut) "help command behaves like --help"

  Run-Pair "no arguments" @()
  Assert ($pairA.code -eq 0 -and $pairA.out -ceq $helpOut) "no arguments prints the same help and exits 0"

  Run-Pair "unknown argument" @("--no-such-option")
  Assert ($pairA.code -eq 2) "unknown argument exits with usage code 2"
  Assert ($pairA.code -ne 0) "unknown argument exits non-zero"
  Assert ($pairA.out -eq "") "unknown argument writes nothing to stdout"
  Assert ($pairA.err.Contains("error: unknown argument '--no-such-option'")) "stderr names the unknown argument"
  Assert ($pairA.err.Contains("usage: context-moon")) "stderr includes the usage text"

  Run-Pair "extra argument after flag" @("--version", "extra")
  Assert ($pairA.code -eq 2 -and $pairA.err.Contains("unknown argument 'extra'")) "extra argument after a flag is a usage error"

  Step "argv[0] diagnostic (outputs differ by name on purpose)"
  $im = Invoke-Exe $exeMoon @("--invoked-name")
  $imMode = Invoke-Exe $exeMode @("--invoked-name")
  Show "context-moon.exe --invoked-name (exit=$($im.code))" ($im.out + $im.err)
  Show "context-mode.exe --invoked-name (exit=$($imMode.code))" ($imMode.out + $imMode.err)
  Assert ($im.code -eq 0 -and $imMode.code -eq 0) "both names exit 0 for --invoked-name"
  Assert ($im.out -match '(?m)^invoked-name: context-moon\r?$') "context-moon.exe reports invoked-name context-moon"
  Assert ($imMode.out -match '(?m)^invoked-name: context-mode\r?$') "context-mode.exe reports invoked-name context-mode"
  Assert ($im.out.Contains("context-moon.exe") -and $imMode.out.Contains("context-mode.exe")) "invoked-path shows the actual executable path from argv[0]"
} catch {
  Write-Output "FAIL: $($_.Exception.Message)"
  $script:failures++
}

Write-Output ""
if ($script:failures -eq 0) {
  Write-Output "GATE_OK dual-name version=context-moon 0.1.0 sha256=$hashMoon"
} else {
  Write-Output "GATE_FAILED failures=$($script:failures)"
  exit 1
}
