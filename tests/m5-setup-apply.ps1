$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }
function HashOrMissing([string]$path) {
  if (Test-Path -LiteralPath $path) { return (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash }
  return '<missing>'
}
function DirListing([string]$dir) {
  if (-not (Test-Path -LiteralPath $dir)) { return '<missing>' }
  return ((Get-ChildItem -LiteralPath $dir -Force | Sort-Object Name | ForEach-Object { $_.Name + '|' + $_.PSIsContainer }) -join "`n")
}
function LastJsonLine([string]$text, [string]$label) {
  $line = @($text -split "`n" | Where-Object { $_.Trim() -ne '' }) | Select-Object -Last 1
  try { return ($line | ConvertFrom-Json) } catch { Fail ($label + ' is not JSON: ' + $text) }
}
function RunSetup([string[]]$argv) {
  $out = (& $exe @argv 2>&1 | Out-String).Trim()
  return @{ code = $LASTEXITCODE; text = $out }
}
function PluginIds {
  $raw = (& claude plugin list --json 2>$null | Out-String).Trim()
  $plugins = $raw | ConvertFrom-Json
  return @($plugins | Where-Object { $_.id -like 'context-mode@*' })
}
function MarketplaceNames {
  $raw = (& claude plugin marketplace list --json 2>$null | Out-String).Trim()
  $markets = $raw | ConvertFrom-Json
  return @($markets | Where-Object { $_.name -eq 'context-mode' })
}

$claudeCmd = Get-Command claude -ErrorAction SilentlyContinue
if (-not $claudeCmd) { Write-Output 'SKIP claude not found on PATH'; Write-Output 'M5_SETUP_APPLY_SKIP'; exit 0 }
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }

$tmp = Join-Path $root ('_build\m5-setup-apply-' + $PID)
$project = Join-Path $tmp 'project'
$badRepo = Join-Path $tmp 'bad-repo'
if (Test-Path -LiteralPath $tmp) { Remove-Item -Recurse -Force -LiteralPath $tmp }
New-Item -ItemType Directory -Force -Path $project, (Join-Path $badRepo '.claude-plugin') | Out-Null
$realClaudeDir = Join-Path $env:USERPROFILE '.claude'
$realClaudeSettings = Join-Path $realClaudeDir 'settings.json'
$realClaudeJson = Join-Path $env:USERPROFILE '.claude.json'
$beforeReal = (DirListing $realClaudeDir) + "`n--settings--`n" + (HashOrMissing $realClaudeSettings) + "`n--claude-json--`n" + (HashOrMissing $realClaudeJson)

$env:CLAUDE_CONFIG_DIR = $tmp
$env:CONTEXT_MOON_SETUP_HOME = $tmp
$env:CONTEXT_MODE_DATA_DIR = Join-Path $tmp 'ctx'
$env:CONTEXT_MOON_IPC_KEY = [string]$PID
try {
  Write-Output '=== apply and idempotence ==='
  $r = RunSetup @('setup', '--repair', '--agents', 'claude-code', '--yes', '--json')
  $obj = LastJsonLine $r.text 'setup --repair'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'installed' -and @($obj.steps).Count -eq 2) 'setup --repair installs marketplace and plugin'
  $plugins = @(PluginIds)
  Check ($plugins.Count -eq 1 -and $plugins[0].enabled -eq $true) 'setup --repair leaves one enabled context-mode plugin'
  $markets = @(MarketplaceNames)
  Check ($markets.Count -eq 1) 'setup --repair leaves the local marketplace'
  $r = RunSetup @('setup', '--repair', '--agents', 'claude-code', '--yes', '--json')
  $obj = LastJsonLine $r.text 'setup --repair second run'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'already-installed' -and @($obj.steps).Count -eq 0) 'setup --repair is idempotent'

  Write-Output '=== remove and idempotence ==='
  $r = RunSetup @('setup', '--remove', '--agents', 'claude-code', '--yes', '--json')
  $obj = LastJsonLine $r.text 'setup --remove'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'removed') 'setup --remove uninstalls plugin and marketplace'
  Check (@(PluginIds).Count -eq 0 -and @(MarketplaceNames).Count -eq 0) 'setup --remove leaves no plugin or marketplace entry'
  $r = RunSetup @('setup', '--remove', '--agents', 'claude-code', '--yes', '--json')
  $obj = LastJsonLine $r.text 'setup --remove second run'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'already-absent' -and @($obj.steps).Count -eq 0) 'setup --remove is idempotent'

  Write-Output '=== parameter guards ==='
  $r = RunSetup @('setup', '--repair', '--agents', 'claude-code', '--json')
  Check ($r.code -eq 2 -and $r.text -match 'requires --yes') 'repair without --yes is refused'
  $r = RunSetup @('setup', '--repair', '--agents', 'pi', '--yes', '--json')
  Check ($r.code -eq 2 -and $r.text -match 'currently supports only') 'repair for an unsupported host is refused'
  $r = RunSetup @('setup', '--remove', '--yes', '--json')
  Check ($r.code -eq 2 -and $r.text -match 'requires --agents claude-code') 'remove without an explicit host is refused'

  Write-Output '=== failed apply rolls back ==='
  Set-Content -Path (Join-Path $badRepo '.claude-plugin\marketplace.json') -Encoding UTF8 -Value '{"name":"context-mode","owner":{"name":"test"},"plugins":[{"name":"context-mode","source":"./missing-plugin","version":"0.1.0"}]}'
  Push-Location $badRepo
  try {
    $r = RunSetup @('setup', '--repair', '--agents', 'claude-code', '--yes', '--json')
  } finally {
    Pop-Location
  }
  $obj = LastJsonLine $r.text 'failed setup --repair'
  Check ($r.code -eq 1 -and $obj.ok -eq $false -and $obj.outcome -eq 'rolled-back') 'failed apply reports rolled-back'
  Check (@(PluginIds).Count -eq 0 -and @(MarketplaceNames).Count -eq 0) 'failed apply leaves no plugin or marketplace registration'
} finally {
  $afterReal = (DirListing $realClaudeDir) + "`n--settings--`n" + (HashOrMissing $realClaudeSettings) + "`n--claude-json--`n" + (HashOrMissing $realClaudeJson)
  if ($beforeReal -ne $afterReal) {
    Write-Output 'FAIL: real ~/.claude or ~/.claude.json changed during setup apply tests'
    Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
    exit 1
  }
  Write-Output 'PASS real Claude config is unchanged'
}
Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
Write-Output 'M5_SETUP_APPLY_OK'

