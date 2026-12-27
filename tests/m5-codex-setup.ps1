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
function LastJsonLine([string]$text, [string]$label) {
  $line = @($text -split "`n" | Where-Object { $_.Trim() -ne '' }) | Select-Object -Last 1
  try { return ($line | ConvertFrom-Json) } catch { Fail ($label + ' is not JSON: ' + $text) }
}
function RunExe([string[]]$argv) {
  $out = (& $exe @argv 2>&1 | Out-String).Trim()
  return @{ code = $LASTEXITCODE; text = $out }
}
function RunCodex([string[]]$argv) {
  $out = (& codex @argv 2>&1 | Out-String).Trim()
  return @{ code = $LASTEXITCODE; text = $out }
}
function PluginState {
  $r = RunCodex @('plugin', 'list', '--json')
  if ($r.code -ne 0 -or $r.text -eq '') { return $null }
  $parsed = $r.text | ConvertFrom-Json
  return @($parsed.installed | Where-Object { $_.pluginId -eq 'context-mode@context-mode' }) | Select-Object -First 1
}
function MarketplaceState {
  $r = RunCodex @('plugin', 'marketplace', 'list', '--json')
  if ($r.code -ne 0 -or $r.text -eq '') { return $null }
  $parsed = $r.text | ConvertFrom-Json
  return @($parsed.marketplaces | Where-Object { $_.name -eq 'context-mode' }) | Select-Object -First 1
}
function McpState {
  $r = RunCodex @('mcp', 'list', '--json')
  if ($r.code -ne 0 -or $r.text -eq '') { return $null }
  $parsed = ConvertFrom-Json -InputObject $r.text
  return @($parsed | Where-Object { $_.name -eq 'context-mode' }) | Select-Object -First 1
}
function NormPath([string]$p) {
  if ($p -eq '') { return '' }
  return ([IO.Path]::GetFullPath($p) -replace '\\', '/').TrimEnd('/').ToLowerInvariant()
}
function WriteUtf8([string]$path, [string]$text) {
  [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false))
}

$codexCmd = Get-Command codex -ErrorAction SilentlyContinue
if (-not $codexCmd) { Write-Output 'SKIP codex not found on PATH'; Write-Output 'M5_CODEX_SETUP_SKIP'; exit 0 }
& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }

$tmp = Join-Path $root ('_build\m5-codex-setup-' + $PID)
if (Test-Path -LiteralPath $tmp) { Remove-Item -Recurse -Force -LiteralPath $tmp }
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$realConfig = Join-Path $env:USERPROFILE '.codex\config.toml'
$realHooks = Join-Path $env:USERPROFILE '.codex\hooks.json'
$realPlugins = Join-Path $env:USERPROFILE '.codex\plugins\installed_plugins.json'
$beforeReal = (HashOrMissing $realConfig) + '|' + (HashOrMissing $realHooks) + '|' + (HashOrMissing $realPlugins)
$env:CONTEXT_MOON_SETUP_HOME = $tmp

try {
  Write-Output '=== Codex manual legacy entries: preview, guard, migrate ==='
  $codexHome = Join-Path $tmp 'manual'
  New-Item -ItemType Directory -Force -Path $codexHome | Out-Null
  $env:CODEX_HOME = $codexHome
  $config = @'
model = "test"
[mcp_servers.context-mode]
command = "npx"
args = ["context-mode", "--agent", "codex"]

[mcp_servers.other]
command = "echo"
args = ["keep"]
'@
  WriteUtf8 (Join-Path $codexHome 'config.toml') $config
  $hooks = '{"hooks":{"PreToolUse":[{"type":"command","command":"npx context-mode hook --agent codex"},{"type":"command","command":"echo keep"}]}}'
  WriteUtf8 (Join-Path $codexHome 'hooks.json') $hooks
  $configHash = HashOrMissing (Join-Path $codexHome 'config.toml')
  $hooksHash = HashOrMissing (Join-Path $codexHome 'hooks.json')

  $r = RunExe @('migrate', '--agents', 'codex', '--json')
  $obj = LastJsonLine $r.text 'codex migrate preview'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.dryRun -eq $true -and $obj.outcome -eq 'preview' -and @($obj.steps).Count -ge 4) 'codex migrate without --yes previews the plan'
  Check ($null -eq (PluginState) -and $null -eq (MarketplaceState)) 'codex migrate preview installs nothing'
  Check ((HashOrMissing (Join-Path $codexHome 'config.toml')) -eq $configHash -and (HashOrMissing (Join-Path $codexHome 'hooks.json')) -eq $hooksHash) 'codex migrate preview leaves files byte-identical'

  $r = RunExe @('setup', '--repair', '--agents', 'codex', '--yes', '--json')
  $obj = LastJsonLine $r.text 'codex setup repair with legacy entries'
  Check ($r.code -eq 1 -and $obj.ok -eq $false -and $obj.outcome -eq 'legacy-entries') 'codex setup --repair refuses legacy entries'
  Check ($null -eq (PluginState)) 'codex setup --repair does not install over legacy entries'

  $r = RunExe @('migrate', '--agents', 'codex', '--yes', '--json')
  $obj = LastJsonLine $r.text 'codex migrate apply'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'migrated') 'codex migrate --yes cleans legacy entries and installs'
  $cfgText = Get-Content -Raw -LiteralPath (Join-Path $codexHome 'config.toml')
  Check ($cfgText -notmatch 'mcp_servers\.context-mode' -and $cfgText -match 'mcp_servers\.other') 'codex migrate removes only the old MCP table'
  $hooksObj = Get-Content -Raw -LiteralPath (Join-Path $codexHome 'hooks.json') | ConvertFrom-Json
  $commands = @($hooksObj.hooks.PreToolUse | ForEach-Object { $_.command })
  Check ($commands.Count -eq 1 -and $commands[0] -eq 'echo keep') 'codex migrate removes only the legacy hook'
  $plugin = PluginState
  $market = MarketplaceState
  $mcp = McpState
  Check ($null -ne $plugin -and $plugin.enabled -eq $true) 'codex migrate installs the plugin'
  Check ((NormPath $plugin.source.path) -eq (NormPath (Join-Path $root 'hosts\claude-code'))) 'codex migrate installs the Codex-enabled package'
  Check ($null -ne $market -and (NormPath $market.root) -eq (NormPath $root)) 'codex migrate points the marketplace at this repository'
  Check ($null -ne $mcp -and (@($mcp.transport.args) -contains 'codex')) 'codex MCP is registered with --agent codex'

  $r = RunExe @('migrate', '--agents', 'codex', '--yes', '--json')
  $obj = LastJsonLine $r.text 'codex migrate second run'
  Check ($r.code -eq 0 -and $obj.outcome -eq 'already-migrated' -and @($obj.steps).Count -eq 0) 'codex migrate is idempotent'

  $r = RunExe @('setup', '--remove', '--agents', 'codex', '--yes', '--json')
  $obj = LastJsonLine $r.text 'codex setup remove'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'removed') 'codex setup --remove uninstalls plugin and marketplace'
  Check ($null -eq (PluginState) -and $null -eq (MarketplaceState)) 'codex remove leaves no plugin or marketplace'
  $r = RunExe @('setup', '--remove', '--agents', 'codex', '--yes', '--json')
  $obj = LastJsonLine $r.text 'codex setup remove second run'
  Check ($r.code -eq 0 -and $obj.outcome -eq 'already-absent') 'codex setup --remove is idempotent'

  Write-Output '=== Codex clean apply/remove ==='
  $codexHome = Join-Path $tmp 'clean'
  New-Item -ItemType Directory -Force -Path $codexHome | Out-Null
  $env:CODEX_HOME = $codexHome
  $r = RunExe @('setup', '--repair', '--agents', 'codex', '--yes', '--json')
  $obj = LastJsonLine $r.text 'codex setup repair clean'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'installed') 'codex setup --repair installs from the local marketplace'
  $plugin = PluginState
  $market = MarketplaceState
  Check ($null -ne $plugin -and (NormPath $plugin.source.path) -eq (NormPath (Join-Path $root 'hosts\claude-code'))) 'codex clean install uses hosts/claude-code'
  $r = RunExe @('setup', '--repair', '--agents', 'codex', '--yes', '--json')
  $obj = LastJsonLine $r.text 'codex setup repair second run'
  Check ($r.code -eq 0 -and $obj.outcome -eq 'already-installed' -and @($obj.steps).Count -eq 0) 'codex setup --repair is idempotent'
  $r = RunExe @('setup', '--remove', '--agents', 'codex', '--yes', '--json')
  $obj = LastJsonLine $r.text 'codex clean remove'
  Check ($r.code -eq 0 -and $obj.outcome -eq 'removed' -and $null -eq (PluginState) -and $null -eq (MarketplaceState)) 'codex setup --remove clears clean install'

  Write-Output '=== Codex old marketplace/plugin migration ==='
  $codexHome = Join-Path $tmp 'old-market-home'
  New-Item -ItemType Directory -Force -Path $codexHome | Out-Null
  $env:CODEX_HOME = $codexHome
  $oldRepo = Join-Path $tmp 'old-codex-market'
  $oldPlugin = Join-Path $oldRepo 'plugin'
  New-Item -ItemType Directory -Force -Path (Join-Path $oldRepo '.claude-plugin'), $oldPlugin | Out-Null
  Copy-Item -Path (Join-Path $root 'hosts\claude-code\*') -Destination $oldPlugin -Recurse -Force
  Copy-Item -Path (Join-Path $root 'hosts\claude-code\.claude-plugin') -Destination $oldPlugin -Recurse -Force
  Copy-Item -Path (Join-Path $root 'hosts\claude-code\.codex-plugin') -Destination $oldPlugin -Recurse -Force
  foreach ($manifest in @('plugin\.claude-plugin\plugin.json', 'plugin\.codex-plugin\plugin.json')) {
    $m = Get-Content -Raw -LiteralPath (Join-Path $oldRepo $manifest) | ConvertFrom-Json
    $m.version = '0.0.1'
    WriteUtf8 (Join-Path $oldRepo $manifest) ($m | ConvertTo-Json -Depth 10)
  }
  $oldMarket = @{
    name = 'context-mode'; owner = @{ name = 'legacy-test' };
    plugins = @(@{ name = 'context-mode'; description = 'legacy'; source = './plugin'; version = '0.0.1' })
  }
  WriteUtf8 (Join-Path $oldRepo '.claude-plugin\marketplace.json') ($oldMarket | ConvertTo-Json -Depth 10)
  & git -C $oldRepo init -q
  & git -C $oldRepo add .
  & git -C $oldRepo -c user.name=legacy-test -c user.email=legacy@example.com commit -q -m legacy
  if ($LASTEXITCODE -ne 0) { Fail 'could not create old Codex marketplace repo' }
  $r = RunCodex @('plugin', 'marketplace', 'add', $oldRepo, '--json')
  Check ($r.code -eq 0) 'old Codex marketplace adds in isolation'
  $r = RunCodex @('plugin', 'add', 'context-mode@context-mode', '--json')
  Check ($r.code -eq 0) 'old Codex plugin installs in isolation'
  $oldPluginState = PluginState
  Check ($null -ne $oldPluginState -and $oldPluginState.version -eq '0.0.1') 'fixture starts with the old Codex plugin version'

  $r = RunExe @('migrate', '--agents', 'codex', '--json')
  $obj = LastJsonLine $r.text 'codex old marketplace preview'
  Check ($r.code -eq 0 -and $obj.outcome -eq 'preview' -and @($obj.steps | Where-Object { $_ -match 'plugin remove' }).Count -ge 1) 'codex old marketplace preview plans replacement'
  $stillOld = PluginState
  Check ($null -ne $stillOld -and $stillOld.version -eq '0.0.1') 'codex old marketplace preview changes nothing'

  $r = RunExe @('migrate', '--agents', 'codex', '--yes', '--json')
  $obj = LastJsonLine $r.text 'codex old marketplace apply'
  Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'migrated') 'codex migrate replaces the old marketplace and plugin'
  $newPlugin = PluginState
  $newMarket = MarketplaceState
  $newMcp = McpState
  Check ($null -ne $newPlugin -and $newPlugin.version -ne '0.0.1' -and $newPlugin.enabled -eq $true) 'codex migration installs the current plugin'
  Check ((NormPath $newPlugin.source.path) -eq (NormPath (Join-Path $root 'hosts\claude-code'))) 'codex migration uses this repository package'
  Check ($null -ne $newMarket -and (NormPath $newMarket.root) -eq (NormPath $root)) 'codex migration points marketplace at this repository'
  Check ($null -ne $newMcp -and (@($newMcp.transport.args) -contains 'codex')) 'codex migration registers the codex MCP bridge'

  Write-Output '=== Codex guards ==='
  $r = RunExe @('setup', '--repair', '--agents', 'codex', '--profile', 'x', '--yes', '--json')
  Check ($r.code -eq 2 -and $r.text -match '--profile is only valid') 'codex rejects --profile'
  $r = RunExe @('setup', '--repair', '--agents', 'dsh', '--yes', '--json')
  Check ($r.code -eq 2 -and $r.text -match 'requires --profile') 'dsh requires --profile'
  $r = RunExe @('migrate', '--agents', 'pi', '--json')
  Check ($r.code -eq 2) 'migrate rejects unsupported hosts'
} finally {
  $afterReal = (HashOrMissing $realConfig) + '|' + (HashOrMissing $realHooks) + '|' + (HashOrMissing $realPlugins)
  if ($beforeReal -ne $afterReal) {
    Write-Output 'FAIL: real ~/.codex config changed during isolated Codex tests'
    Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
    exit 1
  }
  Write-Output 'PASS real Codex config is unchanged'
}
Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
Write-Output 'M5_CODEX_SETUP_OK'
