$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$failures = New-Object System.Collections.Generic.List[string]

function Run-Check([string]$name, [string[]]$argv, [string]$token) {
  $base = Join-Path $root ('_build\moonbit-migration-' + ($name -replace '[^A-Za-z0-9_.-]', '-'))
  $outLog = $base + '.out.log'
  $errLog = $base + '.err.log'
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $outLog) | Out-Null
  Remove-Item -LiteralPath $outLog, $errLog -ErrorAction SilentlyContinue
  $program = $argv[0]
  $arguments = @($argv | Select-Object -Skip 1)
  $command = Get-Command $program -ErrorAction SilentlyContinue
  if (-not $command) {
    Write-Output ("FAIL {0}: command not found: {1}" -f $name, $program)
    $failures.Add($name)
    return
  }
  $code = $null
  if ($token -ne '') {
    $quotedArgs = @($arguments | ForEach-Object {
      if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    })
    $p = Start-Process -FilePath $command.Source -ArgumentList $quotedArgs -WorkingDirectory $root -NoNewWindow -PassThru -RedirectStandardOutput $outLog -RedirectStandardError $errLog
    $p.WaitForExit()
  } else {
    & $command.Source @arguments *> $outLog
    $code = $LASTEXITCODE
  }
  $text = ''
  foreach ($log in @($outLog, $errLog)) {
    if (Test-Path -LiteralPath $log) {
      $text += (Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue)
    }
  }
  $ok = if ($token -ne '') {
    $text -match [regex]::Escape($token)
  } else {
    $code -eq 0
  }
  if (-not $ok) {
    if ($token -ne '') {
      Write-Output ("FAIL {0} token={1}" -f $name, $token)
    } else {
      Write-Output ("FAIL {0} exit={1}" -f $name, $code)
    }
    $text -split "`r?`n" | Select-Object -Last 30 | ForEach-Object { Write-Output ('  ' + $_) }
    $failures.Add($name)
  } else {
    Write-Output ("PASS {0}" -f $name)
  }
}

Run-Check 'c-surface' @('powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'tests\c-surface.ps1')) 'C_SURFACE_OK'
Run-Check 'moon-update' @('moon', 'update') ''
Run-Check 'moon-check' @('moon', 'check', '--target', 'native') ''
Run-Check 'moon-test' @('moon', 'test', '--target', 'native') ''

$gates = @(
  @{ Name = 'm1-gate'; Script = 'm1-gate.ps1'; Token = 'M1_GATE_OK' },
  @{ Name = 'm2-gate'; Script = 'm2-gate.ps1'; Token = 'M2_GATE_OK' },
  @{ Name = 'm2-completion'; Script = 'm2-completion.ps1'; Token = 'M2_COMPLETION_OK' },
  @{ Name = 'm3-next'; Script = 'm3-next.ps1'; Token = 'M3_NEXT_OK' },
  @{ Name = 'm4-exec'; Script = 'm4-exec.ps1'; Token = 'M4_EXEC_OK' },
  @{ Name = 'm5-setup'; Script = 'm5-setup.ps1'; Token = 'M5_SETUP_OK' },
  @{ Name = 'm5-upgrade'; Script = 'm5-upgrade.ps1'; Token = 'M5_UPGRADE_OK' }
)

foreach ($gate in $gates) {
  $scriptPath = Join-Path $root ('tests\' + $gate.Script)
  if (-not (Test-Path -LiteralPath $scriptPath)) {
    Write-Output ("FAIL {0}: missing {1}" -f $gate.Name, $scriptPath)
    $failures.Add($gate.Name)
    continue
  }
  Run-Check $gate.Name @('powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath) $gate.Token
}

if ($failures.Count -gt 0) {
  Write-Output ('MOONBIT_MIGRATION_FAILED: ' + ($failures -join ','))
  exit 1
}
Write-Output 'MOONBIT_MIGRATION_OK'
