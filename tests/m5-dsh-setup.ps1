$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }
function LastJsonLine([string]$text, [string]$label) {
  $line = @($text -split "`n" | Where-Object { $_.Trim() -ne '' }) | Select-Object -Last 1
  try { return ($line | ConvertFrom-Json) } catch { Fail ($label + ' is not JSON: ' + $text) }
}
function RunExe([string[]]$argv) {
  $out = (& $exe @argv 2>&1 | Out-String).Trim()
  return @{ code = $LASTEXITCODE; text = $out }
}
function ReadPackage([string]$profileDir) {
  return (Get-Content -Raw -LiteralPath (Join-Path $profileDir 'package.json') | ConvertFrom-Json)
}
function WriteUtf8([string]$path, [string]$text) {
  [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false))
}
function DumpConfig([string]$profile) {
  return (& dsh --profile $profile --dump-config 2>&1 | Out-String)
}

$dshCmd = Get-Command dsh -ErrorAction SilentlyContinue
if (-not $dshCmd) { Write-Output 'SKIP dsh not found on PATH'; Write-Output 'M5_DSH_SETUP_SKIP'; exit 0 }
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }

$tmp = Join-Path $root ('_build\m5-dsh-setup-' + $PID)
if (Test-Path -LiteralPath $tmp) { Remove-Item -Recurse -Force -LiteralPath $tmp }
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$profile = 'm5dsh' + $PID
$legacyProfile = 'm5dshlegacy' + $PID
$providerProfile = 'm5dshprovider' + $PID
$missingProfile = 'm5dshmissing' + $PID
$realDshHome = Join-Path $env:USERPROFILE '.dsh'
$env:DSH_HOME = $tmp
$env:CONTEXT_MOON_SETUP_HOME = $tmp

try {
  Write-Output '=== DSH profile setup ==='
  & dsh $profile --from-default-profile headless --dump-config *> (Join-Path $tmp 'create-profile.log')
  Check ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath (Join-Path $tmp "profiles\$profile\package.json"))) 'isolated DSH profile is created'
  Check (-not (Test-Path -LiteralPath (Join-Path $realDshHome "profiles\$profile"))) 'DSH profile was not created in the real home'

  $r = RunExe @('setup', '--repair', '--agents', 'dsh', '--profile', $profile, '--yes', '--json')
  $obj = LastJsonLine $r.text 'dsh setup repair'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.host -eq 'dsh' -and $obj.outcome -eq 'installed') 'dsh setup --repair installs the bundle'
  $pkg = ReadPackage (Join-Path $tmp "profiles\$profile")
  Check ($pkg.dependencies.'@morning-start/dsh-context-moon' -match 'hosts/dsh') 'dsh profile dependency points at hosts/dsh'
  Check (@($pkg.dsh.profile.bundles) -contains '@morning-start/dsh-context-moon') 'dsh profile bundle list includes context-moon'
  $dump = DumpConfig $profile
  Check ($dump -match 'id: context-moon') 'installed dsh profile composes the context-moon row'

  $r = RunExe @('setup', '--repair', '--agents', 'dsh', '--profile', $profile, '--yes', '--json')
  $obj = LastJsonLine $r.text 'dsh setup repair second run'
  Check ($r.code -eq 0 -and $obj.outcome -eq 'already-installed' -and @($obj.steps).Count -eq 0) 'dsh setup --repair is idempotent'

  $r = RunExe @('setup', '--remove', '--agents', 'dsh', '--profile', $profile, '--yes', '--json')
  $obj = LastJsonLine $r.text 'dsh setup remove'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'removed') 'dsh setup --remove uninstalls the bundle'
  $pkg = ReadPackage (Join-Path $tmp "profiles\$profile")
  Check ($null -eq $pkg.dependencies.'@morning-start/dsh-context-moon' -and @($pkg.dsh.profile.bundles) -notcontains '@morning-start/dsh-context-moon') 'dsh remove drops dependency and bundle entry'
  $dump = DumpConfig $profile
  Check ($dump -notmatch 'id: context-moon') 'removed dsh profile no longer composes context-moon'

  $r = RunExe @('setup', '--remove', '--agents', 'dsh', '--profile', $profile, '--yes', '--json')
  $obj = LastJsonLine $r.text 'dsh setup remove second run'
  Check ($r.code -eq 0 -and $obj.outcome -eq 'already-absent' -and @($obj.steps).Count -eq 0) 'dsh setup --remove is idempotent'

  Write-Output '=== DSH guards ==='
  & dsh $legacyProfile --from-default-profile headless --dump-config *> (Join-Path $tmp 'create-legacy-profile.log')
  $legacyDir = Join-Path $tmp "profiles\$legacyProfile"
  $legacyPkg = ReadPackage $legacyDir
  $legacyBundles = @($legacyPkg.dsh.profile.bundles) + @('context-mode')
  $legacyPkg.dsh.profile.bundles = $legacyBundles
  $legacyPkg | Add-Member -NotePropertyName dependencies -NotePropertyValue @{ 'context-mode' = '1.0.0' } -Force
  WriteUtf8 (Join-Path $legacyDir 'package.json') ($legacyPkg | ConvertTo-Json -Depth 10)
  $r = RunExe @('setup', '--repair', '--agents', 'dsh', '--profile', $legacyProfile, '--yes', '--json')
  $obj = LastJsonLine $r.text 'dsh setup legacy guard'
  Check ($r.code -eq 1 -and $obj.ok -eq $false -and $obj.outcome -eq 'legacy-entries') 'dsh setup --repair refuses legacy dependencies'
  $pkg = ReadPackage $legacyDir
  Check ($null -eq $pkg.dependencies.'@morning-start/dsh-context-moon') 'dsh legacy guard installs nothing'

  $r = RunExe @('migrate', '--agents', 'dsh', '--profile', $legacyProfile, '--json')
  $obj = LastJsonLine $r.text 'dsh migrate preview'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'preview' -and @($obj.steps | Where-Object { $_ -match 'context-mode' }).Count -ge 1) 'dsh migrate previews the legacy package replacement'
  $pkg = ReadPackage $legacyDir
  Check ($pkg.dependencies.'context-mode' -eq '1.0.0' -and $null -eq $pkg.dependencies.'@morning-start/dsh-context-moon') 'dsh migrate preview changes nothing'

  $r = RunExe @('migrate', '--agents', 'dsh', '--profile', $legacyProfile, '--yes', '--json')
  $obj = LastJsonLine $r.text 'dsh migrate apply'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'migrated') 'dsh migrate replaces the legacy context-mode package'
  $pkg = ReadPackage $legacyDir
  Check ($null -eq $pkg.dependencies.'context-mode' -and @($pkg.dsh.profile.bundles) -notcontains 'context-mode') 'dsh migrate removes the legacy dependency and bundle'
  Check ($pkg.dependencies.'@morning-start/dsh-context-moon' -match 'hosts/dsh' -and @($pkg.dsh.profile.bundles) -contains '@morning-start/dsh-context-moon') 'dsh migrate installs the companion bundle'

  $r = RunExe @('migrate', '--agents', 'dsh', '--profile', $legacyProfile, '--yes', '--json')
  $obj = LastJsonLine $r.text 'dsh migrate second run'
  Check ($r.code -eq 0 -and $obj.outcome -eq 'already-migrated' -and @($obj.steps).Count -eq 0) 'dsh migrate is idempotent'

  & dsh $providerProfile --from-default-profile headless --dump-config *> (Join-Path $tmp 'create-provider-profile.log')
  $providerDir = Join-Path $tmp "profiles\$providerProfile"
  $providerPkg = ReadPackage $providerDir
  $providerPkg | Add-Member -NotePropertyName dependencies -NotePropertyValue @{ 'dsh-context-enhance' = '1.0.0' } -Force
  WriteUtf8 (Join-Path $providerDir 'package.json') ($providerPkg | ConvertTo-Json -Depth 10)
  $r = RunExe @('setup', '--repair', '--agents', 'dsh', '--profile', $providerProfile, '--yes', '--json')
  $obj = LastJsonLine $r.text 'dsh provider guard'
  Check ($r.code -eq 1 -and $obj.outcome -eq 'legacy-entries') 'dsh setup refuses the external provider route'
  $r = RunExe @('migrate', '--agents', 'dsh', '--profile', $providerProfile, '--yes', '--json')
  $obj = LastJsonLine $r.text 'dsh provider migrate guard'
  Check ($r.code -eq 1 -and $obj.ok -eq $false -and $obj.error -match 'independent provider route') 'dsh migrate refuses to rewrite the external provider route'

  $r = RunExe @('setup', '--repair', '--agents', 'dsh', '--profile', $missingProfile, '--yes', '--json')
  $obj = LastJsonLine $r.text 'dsh missing profile guard'
  Check ($r.code -eq 1 -and $obj.outcome -eq 'failed' -and $obj.error -match 'does not exist') 'dsh setup requires an existing profile'
  Check (-not (Test-Path -LiteralPath (Join-Path $tmp "profiles\$missingProfile"))) 'dsh missing-profile guard creates no profile'

  $r = RunExe @('setup', '--repair', '--agents', 'dsh', '--yes', '--json')
  Check ($r.code -eq 2 -and $r.text -match 'requires --profile') 'dsh setup requires --profile'
} finally {
  if (Test-Path -LiteralPath (Join-Path $realDshHome "profiles\$profile")) {
    Write-Output 'FAIL: real DSH home gained an isolated test profile'
    Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
    exit 1
  }
  Write-Output 'PASS real DSH profiles were not touched'
}
Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
Write-Output 'M5_DSH_SETUP_OK'
