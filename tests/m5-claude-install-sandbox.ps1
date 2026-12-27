$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$claudeCmd = Get-Command claude -ErrorAction SilentlyContinue
if (-not $claudeCmd) {
  Write-Output 'SKIP claude not found on PATH'
  Write-Output 'M5_CLAUDE_INSTALL_SKIP'
  exit 0
}
$claude = $claudeCmd.Source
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
function JsonOf([string]$text, [string]$label) {
  try { return ($text | ConvertFrom-Json) } catch { Fail ($label + ' is not JSON: ' + $text) }
}
function LastJsonLine([string]$text, [string]$label) {
  $line = @($text -split "`n" | Where-Object { $_.Trim() -ne '' }) | Select-Object -Last 1
  try { return ($line | ConvertFrom-Json) } catch { Fail ($label + ' is not JSON: ' + $text) }
}

$tmp = Join-Path $root ('_build\claude-install-sandbox-' + $PID)
$project = Join-Path $tmp 'project'
if (Test-Path -LiteralPath $tmp) { Remove-Item -Recurse -Force -LiteralPath $tmp }
New-Item -ItemType Directory -Force -Path $project | Out-Null
$realClaudeDir = Join-Path $env:USERPROFILE '.claude'
$realClaudeSettings = Join-Path $realClaudeDir 'settings.json'
$realClaudeJson = Join-Path $env:USERPROFILE '.claude.json'
$beforeReal = (DirListing $realClaudeDir) + "`n--settings--`n" + (HashOrMissing $realClaudeSettings) + "`n--claude-json--`n" + (HashOrMissing $realClaudeJson)

$env:CLAUDE_CONFIG_DIR = $tmp
$env:CONTEXT_MODE_DATA_DIR = Join-Path $tmp 'ctx'
$env:CONTEXT_MOON_IPC_KEY = 'claude-install-sandbox-' + $PID
try {
  Push-Location $project
  try {
    Write-Output '=== marketplace validate ==='
    $raw = (& $claude plugin validate $root --json 2>$null | Out-String).Trim()
    $code = $LASTEXITCODE
    $val = JsonOf $raw 'marketplace validate --json'
    Check ($code -eq 0 -and $val.success -eq $true -and $val.manifest.type -eq 'marketplace' -and $val.target -match '\.claude-plugin[\\/]marketplace\.json$') 'root marketplace manifest validates'

    Write-Output '=== marketplace add ==='
    $raw = (& $claude plugin marketplace add $root --json 2>&1 | Out-String).Trim()
    $code = $LASTEXITCODE
    $added = LastJsonLine $raw 'marketplace add --json'
    Check ($code -eq 0 -and $added.outcome -eq 'ok' -and $added.marketplace -eq 'context-mode') 'local marketplace is added to the isolated config'
    $raw = (& $claude plugin marketplace list --json 2>$null | Out-String).Trim()
    $markets = JsonOf $raw 'marketplace list --json'
    Check (@($markets | Where-Object { $_.name -eq 'context-mode' }).Count -eq 1) 'marketplace list uses the isolated config'

    Write-Output '=== plugin install ==='
    $raw = (& $claude plugin install context-mode@context-mode --json -y 2>&1 | Out-String).Trim()
    $code = $LASTEXITCODE
    $installed = LastJsonLine $raw 'plugin install --json'
    Check ($code -eq 0 -and $installed.outcome -eq 'ok' -and $installed.pluginId -eq 'context-mode@context-mode') 'plugin installs from the local marketplace'

    $raw = (& $claude plugin list --json 2>$null | Out-String).Trim()
    $plugins = JsonOf $raw 'plugin list --json'
    $entries = @($plugins | Where-Object { $_.id -eq 'context-mode@context-mode' })
    Check ($entries.Count -eq 1 -and $entries[0].version -eq '0.1.0' -and $entries[0].enabled -eq $true -and $entries[0].mcpServers.'context-mode'.command -eq 'context-moon') 'installed plugin is enabled and points at context-moon'

    $out = (& $claude plugin details context-mode@context-mode 2>&1 | Out-String).Trim()
    Check ($LASTEXITCODE -eq 0 -and $out -match 'context-mode 0\.1\.0' -and $out -match 'Source: context-mode@context-mode' -and $out -match 'Hooks \(5\)' -and $out -match 'MCP servers \(1\)') 'installed plugin exposes 5 hooks and 1 MCP server'

    $cfg = Join-Path $tmp '.claude.json'
    if (-not (Test-Path -LiteralPath $cfg)) { Set-Content -Path $cfg -Value '{}' -Encoding UTF8 }
    $cfgObj = Get-Content -LiteralPath $cfg -Raw | ConvertFrom-Json
    $projectKey = $project.Replace('\', '/')
    $projects = if ($cfgObj.PSObject.Properties.Name -contains 'projects') { $cfgObj.projects } else { [pscustomobject]@{} }
    $projects | Add-Member -NotePropertyName $projectKey -NotePropertyValue ([pscustomobject]@{ hasTrustDialogAccepted = $true }) -Force
    $cfgObj | Add-Member -NotePropertyName projects -NotePropertyValue $projects -Force
    $cfgObj | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $cfg -Encoding UTF8
    $exeDir = Join-Path $root '_build\native\debug\build\cmd\context-moon'
    Check (Test-Path -LiteralPath (Join-Path $exeDir 'context-moon.exe')) 'context-moon binary is built for MCP health'
    $env:Path = $exeDir + [IO.Path]::PathSeparator + $env:Path
    $out = (& $claude mcp list 2>&1 | Out-String).Trim()
    Check ($LASTEXITCODE -eq 0 -and $out -match 'plugin:context-mode:context-mode' -and $out -match 'context-moon mcp --agent claude-code' -and $out -match 'Connected' -and $out -notmatch 'Not checked') 'installed plugin MCP server is registered and connects in the isolated environment'

    $cache = Join-Path $tmp 'plugins\cache\context-mode'
    Check (Test-Path -LiteralPath $cache) 'plugin files live under the isolated config cache'

    Write-Output '=== uninstall and remove ==='
    $raw = (& $claude plugin uninstall context-mode@context-mode --json -y 2>&1 | Out-String).Trim()
    $code = $LASTEXITCODE
    $uninstalled = LastJsonLine $raw 'plugin uninstall --json'
    Check ($code -eq 0 -and $uninstalled.outcome -eq 'ok') 'plugin uninstalls from the isolated config'
    $raw = (& $claude plugin list --json 2>$null | Out-String).Trim()
    $plugins = JsonOf $raw 'plugin list after uninstall'
    Check (@($plugins | Where-Object { $_.id -like 'context-mode@*' }).Count -eq 0) 'no context-mode plugin remains after uninstall'

    $raw = (& $claude plugin marketplace remove context-mode --json 2>&1 | Out-String).Trim()
    $code = $LASTEXITCODE
    $removed = LastJsonLine $raw 'marketplace remove --json'
    Check ($code -eq 0 -and $removed.outcome -eq 'ok') 'marketplace is removed from the isolated config'
    $raw = (& $claude plugin marketplace list --json 2>$null | Out-String).Trim()
    $markets = JsonOf $raw 'marketplace list after remove'
    Check (@($markets | Where-Object { $_.name -eq 'context-mode' }).Count -eq 0) 'no context-mode marketplace remains after remove'
    Check (Test-Path -LiteralPath $cache) 'orphaned plugin cache remains only in the temporary config'

    Check (Test-Path -LiteralPath (Join-Path $tmp '.claude.json')) 'CLAUDE_CONFIG_DIR is used for the temporary config'
  } finally {
    Pop-Location
  }
} finally {
  $afterReal = (DirListing $realClaudeDir) + "`n--settings--`n" + (HashOrMissing $realClaudeSettings) + "`n--claude-json--`n" + (HashOrMissing $realClaudeJson)
  if ($beforeReal -ne $afterReal) {
    Write-Output 'FAIL: real ~/.claude or ~/.claude.json changed during the isolated install test'
    Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
    exit 1
  }
  Write-Output 'PASS real Claude config is unchanged'
}
Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
Write-Output 'M5_CLAUDE_INSTALL_OK'
