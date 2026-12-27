$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
New-Item -ItemType Directory -Force -Path (Join-Path $root '_build') | Out-Null
$failures = New-Object System.Collections.Generic.List[string]

Write-Output '=== M3 acceptance gates ==='
$gates = @(
  @{ Name = 'm3-hooks'; Script = 'm3-hooks.ps1'; Token = 'M3_HOOKS_OK' },
  @{ Name = 'm3-pi'; Script = 'm3-pi.ps1'; Token = 'M3_PI_OK' },
  @{ Name = 'm3-dsh'; Script = 'm3-dsh.ps1'; Token = 'M3_DSH_OK' },
  @{ Name = 'm3-dsh-sandbox'; Script = 'm3-dsh-sandbox.ps1'; Token = 'M3_DSH_SANDBOX_OK' },
  @{ Name = 'm3-upstream-replay'; Script = 'm3-upstream-replay.ps1'; Token = 'M3_UPSTREAM_REPLAY_OK' },
  @{ Name = 'm3-tools'; Script = 'm3-tools.ps1'; Token = 'M3_TOOLS_OK' }
)
foreach ($gate in $gates) {
  $scriptPath = Join-Path $root ('tests\' + $gate.Script)
  if (-not (Test-Path $scriptPath)) { Write-Output ('FAIL ' + $gate.Name + ': missing ' + $scriptPath); $failures.Add($gate.Name); continue }
  $log = Join-Path $root ('_build\m3-next-' + $gate.Name + '.log')
  & powershell -NoProfile -ExecutionPolicy Bypass -File $scriptPath *> $log
  $code = $LASTEXITCODE
  $text = if (Test-Path $log) { Get-Content $log -Raw } else { '' }
  if ($code -ne 0 -or $text -notmatch [regex]::Escape($gate.Token)) {
    Write-Output ('FAIL ' + $gate.Name + ' exit=' + $code + ' token=' + $gate.Token)
    if (Test-Path $log) { Get-Content $log -Tail 20 | ForEach-Object { Write-Output ('  ' + $_) } }
    $failures.Add($gate.Name)
  } else {
    Write-Output ('PASS ' + $gate.Name)
  }
}

Write-Output '=== tool-name cross-check ==='
$expected = @('ctx_execute','ctx_batch','ctx_index','ctx_search','ctx_resume','ctx_stats','ctx_doctor','ctx_upgrade','ctx_purge')
$toolsText = Get-Content -Raw (Join-Path $root 'core\tools\tools.mbt')
$sandboxText = Get-Content -Raw (Join-Path $root 'tests\m3-dsh-sandbox.ps1')
$missingCore = @($expected | Where-Object { -not $toolsText.Contains('"' + $_ + '"') })
$missingSandbox = @($expected | Where-Object { -not $sandboxText.Contains($_) })
if ($missingCore.Count -gt 0) { Write-Output ('FAIL core tools list missing: ' + ($missingCore -join ',')); $failures.Add('core-tools') } else { Write-Output 'PASS core ctx_* list' }
if ($missingSandbox.Count -gt 0) { Write-Output ('FAIL DSH sandbox expected list missing: ' + ($missingSandbox -join ',')); $failures.Add('dsh-tools') } else { Write-Output 'PASS DSH expected ctx_* list' }

Write-Output '=== moon check/test ==='
$checkLog = Join-Path $root '_build\m3-next-moon-check.log'
& moon check --target native *> $checkLog
if ($LASTEXITCODE -ne 0) { Write-Output ('FAIL moon check exit=' + $LASTEXITCODE); Get-Content $checkLog -Tail 20 | ForEach-Object { Write-Output ('  ' + $_) }; $failures.Add('moon-check') } else { Write-Output 'PASS moon check' }
$testLog = Join-Path $root '_build\m3-next-moon-test.log'
& moon test --target native *> $testLog
if ($LASTEXITCODE -ne 0) { Write-Output ('FAIL moon test exit=' + $LASTEXITCODE); Get-Content $testLog -Tail 20 | ForEach-Object { Write-Output ('  ' + $_) }; $failures.Add('moon-test') } else { Write-Output 'PASS moon test' }

if ($failures.Count -gt 0) { Write-Output ('M3_NEXT_FAILED: ' + ($failures -join ',')); exit 1 }
Write-Output 'M3_NEXT_OK'
