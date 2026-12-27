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
function RunExe([string[]]$argv) {
  $out = (& $exe @argv 2>&1 | Out-String).Trim()
  return @{ code = $LASTEXITCODE; text = $out }
}
function PluginItems {
  $raw = (& claude plugin list --json 2>$null | Out-String).Trim()
  if ($raw -eq '') { return @() }
  $plugins = $raw | ConvertFrom-Json
  return @($plugins | Where-Object { $_.id -like 'context-mode@*' })
}
function MarketplaceItems {
  $raw = (& claude plugin marketplace list --json 2>$null | Out-String).Trim()
  if ($raw -eq '') { return @() }
  $markets = $raw | ConvertFrom-Json
  return @($markets | Where-Object { $_.name -eq 'context-mode' })
}
function MarketPath([object]$market) {
  if ($market.path) { return [string]$market.path }
  if ($market.installLocation) { return [string]$market.installLocation }
  return ''
}
function NormPath([string]$p) {
  if ($p -eq '') { return '' }
  return ([IO.Path]::GetFullPath($p) -replace '\\', '/').TrimEnd('/').ToLowerInvariant()
}
function ReadJson([string]$path) {
  return (Get-Content -Raw -LiteralPath $path | ConvertFrom-Json)
}

$claudeCmd = Get-Command claude -ErrorAction SilentlyContinue
if (-not $claudeCmd) { Write-Output 'SKIP claude not found on PATH'; Write-Output 'M5_MIGRATE_SKIP'; exit 0 }
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }

$tmp = Join-Path $root ('_build\m5-migrate-' + $PID)
$tmpOld = Join-Path $root ('_build\m5-migrate-old-' + $PID)
if (Test-Path -LiteralPath $tmp) { Remove-Item -Recurse -Force -LiteralPath $tmp }
if (Test-Path -LiteralPath $tmpOld) { Remove-Item -Recurse -Force -LiteralPath $tmpOld }
New-Item -ItemType Directory -Force -Path $tmp, $tmpOld | Out-Null
$realClaudeDir = Join-Path $env:USERPROFILE '.claude'
$realClaudeSettings = Join-Path $realClaudeDir 'settings.json'
$realClaudeJson = Join-Path $env:USERPROFILE '.claude.json'
$beforeReal = (DirListing $realClaudeDir) + "`n--settings--`n" + (HashOrMissing $realClaudeSettings) + "`n--claude-json--`n" + (HashOrMissing $realClaudeJson)

try {
  $env:CLAUDE_CONFIG_DIR = $tmp
  $env:CONTEXT_MOON_SETUP_HOME = $tmp
  $env:CONTEXT_MODE_DATA_DIR = Join-Path $tmp 'ctx'
  $env:CONTEXT_MOON_IPC_KEY = [string]$PID

  Write-Output '=== manual legacy settings: preview, guard, migrate ==='
  $settings = @'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Read",
        "hooks": [
          { "type": "command", "command": "npx context-mode hook --agent claude-code" },
          { "type": "command", "command": "echo keep-user-hook" }
        ]
      }
    ],
    "PostToolUse": [
      { "type": "command", "command": "node /old/context-mode/dist/hook.mjs" }
    ],
    "UserPromptSubmit": [
      { "type": "command", "command": "echo keep-prompt-hook" }
    ]
  },
  "keep": { "x": 1 }
}
'@
  Set-Content -Path (Join-Path $tmp 'settings.json') -Encoding UTF8 -Value $settings
  $claudeJson = '{"mcpServers":{"context-mode":{"command":"npx","args":["context-mode","--agent","claude-code"]},"other":{"command":"echo","args":["hi"]}}}'
  Set-Content -Path (Join-Path $tmp '.claude.json') -Encoding UTF8 -Value $claudeJson
  # A first Claude CLI read initializes host metadata in .claude.json; do it
  # before taking the preview snapshot so the preview itself is checked.
  & claude plugin list --json *> $null
  & claude plugin marketplace list --json *> $null
  $settingsHash = HashOrMissing (Join-Path $tmp 'settings.json')
  $claudeJsonHash = HashOrMissing (Join-Path $tmp '.claude.json')

  $r = RunExe @('migrate', '--agents', 'claude-code', '--json')
  $obj = LastJsonLine $r.text 'migrate preview'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.dryRun -eq $true -and $obj.outcome -eq 'preview' -and @($obj.steps).Count -ge 4) 'migrate without --yes previews the plan'
  Check (@(PluginItems).Count -eq 0 -and @(MarketplaceItems).Count -eq 0) 'migrate preview installs nothing'
  Check ((HashOrMissing (Join-Path $tmp 'settings.json')) -eq $settingsHash -and (HashOrMissing (Join-Path $tmp '.claude.json')) -eq $claudeJsonHash) 'migrate preview leaves settings byte-identical'

  $r = RunExe @('setup', '--repair', '--agents', 'claude-code', '--yes', '--json')
  $obj = LastJsonLine $r.text 'setup --repair with legacy entries'
  Check ($r.code -eq 1 -and $obj.ok -eq $false -and $obj.outcome -eq 'legacy-entries') 'setup --repair refuses legacy entries and points to migrate'
  Check (@(PluginItems).Count -eq 0 -and @(MarketplaceItems).Count -eq 0) 'setup --repair does not silently install over legacy entries'

  $r = RunExe @('migrate', '--agents', 'claude-code', '--yes', '--json')
  $obj = LastJsonLine $r.text 'migrate apply'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.dryRun -eq $false -and $obj.outcome -eq 'migrated') 'migrate --yes replaces legacy entries'
  $plugins = @(PluginItems)
  $markets = @(MarketplaceItems)
  Check ($plugins.Count -eq 1 -and $plugins[0].enabled -eq $true) 'migrate installs one enabled context-mode plugin'
  Check ($markets.Count -eq 1 -and (NormPath (MarketPath $markets[0])) -eq (NormPath $root)) 'migrate points the marketplace at this repository'
  $s = ReadJson (Join-Path $tmp 'settings.json')
  $pre = @($s.hooks.PreToolUse)
  $preCommands = @($pre | ForEach-Object { $_.hooks } | ForEach-Object { $_.command })
  Check ($preCommands.Count -eq 1 -and $preCommands[0] -eq 'echo keep-user-hook') 'migrate removes only the legacy PreToolUse hook'
  Check ($null -eq $s.hooks.PostToolUse) 'migrate removes a PostToolUse group that only held a legacy hook'
  Check (@($s.hooks.UserPromptSubmit).Count -eq 1 -and $s.hooks.UserPromptSubmit[0].command -eq 'echo keep-prompt-hook') 'migrate keeps a user hook in another event'
  Check ($s.keep.x -eq 1) 'migrate preserves unrelated settings'
  $cj = ReadJson (Join-Path $tmp '.claude.json')
  Check ($null -eq $cj.mcpServers.'context-mode' -and $cj.mcpServers.other.command -eq 'echo') 'migrate removes only the old top-level context-mode MCP server'

  $r = RunExe @('migrate', '--agents', 'claude-code', '--yes', '--json')
  $obj = LastJsonLine $r.text 'migrate second run'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'already-migrated' -and @($obj.steps).Count -eq 0) 'migrate is idempotent'

  Write-Output '=== old marketplace/plugin: preview and replacement ==='
  $env:CLAUDE_CONFIG_DIR = $tmpOld
  $env:CONTEXT_MOON_SETUP_HOME = $tmpOld
  $env:CONTEXT_MODE_DATA_DIR = Join-Path $tmpOld 'ctx'
  $env:CONTEXT_MOON_IPC_KEY = [string]($PID + 1)
  $oldRepo = Join-Path $tmpOld 'old-repo'
  $oldPlugin = Join-Path $oldRepo 'plugin'
  New-Item -ItemType Directory -Force -Path (Join-Path $oldRepo '.claude-plugin'), $oldPlugin | Out-Null
  Copy-Item -Path (Join-Path $root 'hosts\claude-code\*') -Destination $oldPlugin -Recurse -Force
  $oldPluginManifest = ReadJson (Join-Path $oldPlugin '.claude-plugin\plugin.json')
  $oldPluginManifest.version = '0.0.1'
  $oldPluginManifest | ConvertTo-Json -Depth 10 | Set-Content -Path (Join-Path $oldPlugin '.claude-plugin\plugin.json') -Encoding UTF8
  $oldMarket = @{
    name = 'context-mode'
    description = 'legacy test marketplace'
    owner = @{ name = 'legacy-test' }
    plugins = @(@{ name = 'context-mode'; description = 'legacy context-mode'; source = './plugin'; version = '0.0.1' })
  }
  $oldMarket | ConvertTo-Json -Depth 10 | Set-Content -Path (Join-Path $oldRepo '.claude-plugin\marketplace.json') -Encoding UTF8
  & git -C $oldRepo init -q
  & git -C $oldRepo add .
  & git -C $oldRepo -c user.name=legacy-test -c user.email=legacy@example.com commit -q -m legacy
  if ($LASTEXITCODE -ne 0) { Fail 'could not initialize old marketplace repo' }
  $raw = (& claude plugin marketplace add $oldRepo --json 2>&1 | Out-String).Trim()
  $obj = LastJsonLine $raw 'add old marketplace'
  Check ($LASTEXITCODE -eq 0 -and $obj.outcome -eq 'ok') 'old marketplace can be installed in the isolated config'
  $raw = (& claude plugin install context-mode@context-mode --json -y 2>&1 | Out-String).Trim()
  $obj = LastJsonLine $raw 'install old plugin'
  Check ($LASTEXITCODE -eq 0 -and $obj.outcome -eq 'ok') 'old plugin can be installed in the isolated config'
  $oldItems = @(PluginItems)
  Check ($oldItems.Count -eq 1 -and $oldItems[0].version -eq '0.0.1') 'fixture starts with the old plugin version'
  $oldMarketPath = MarketPath (@(MarketplaceItems)[0])
  Check ((NormPath $oldMarketPath) -notin @((NormPath $root), '')) 'fixture marketplace points away from this repository'

  $r = RunExe @('migrate', '--agents', 'claude-code', '--json')
  $obj = LastJsonLine $r.text 'migrate old marketplace preview'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'preview' -and (@($obj.steps) -match 'legacy marketplace').Count -ge 1) 'old marketplace is reported in the preview'
  $previewItems = @(PluginItems)
  Check ($previewItems.Count -eq 1 -and $previewItems[0].version -eq '0.0.1' -and (NormPath (MarketPath (@(MarketplaceItems)[0]))) -eq (NormPath $oldMarketPath)) 'old marketplace preview changes nothing'

  $r = RunExe @('migrate', '--agents', 'claude-code', '--yes', '--json')
  $obj = LastJsonLine $r.text 'migrate old marketplace apply'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'migrated') 'migrate replaces the old marketplace/plugin'
  $newItems = @(PluginItems)
  $newMarkets = @(MarketplaceItems)
  Check ($newItems.Count -eq 1 -and $newItems[0].version -ne '0.0.1' -and $newItems[0].enabled -eq $true) 'migrated plugin is the current local version'
  Check ($newMarkets.Count -eq 1 -and (NormPath (MarketPath $newMarkets[0])) -eq (NormPath $root)) 'migrated marketplace points at this repository'

  $r = RunExe @('migrate', '--agents', 'claude-code', '--yes', '--json')
  $obj = LastJsonLine $r.text 'migrate old marketplace second run'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'already-migrated') 'migrated installation is idempotent'
} finally {
  $afterReal = (DirListing $realClaudeDir) + "`n--settings--`n" + (HashOrMissing $realClaudeSettings) + "`n--claude-json--`n" + (HashOrMissing $realClaudeJson)
  if ($beforeReal -ne $afterReal) {
    Write-Output 'FAIL: real ~/.claude or ~/.claude.json changed during migrate tests'
    Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force -LiteralPath $tmpOld -ErrorAction SilentlyContinue
    exit 1
  }
  Write-Output 'PASS real Claude config is unchanged'
}
Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force -LiteralPath $tmpOld -ErrorAction SilentlyContinue
Write-Output 'M5_MIGRATE_OK'
