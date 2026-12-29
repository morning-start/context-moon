$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
$rpc = Join-Path $root '_build\native\debug\build\spike\rpc_probe\rpc_probe.exe'
function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); try { & $rpc shutdown *> $null } catch {}; exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }
function LastJson([string]$text, [string]$label) {
  $line = @($text -split "`n" | Where-Object { $_.Trim() -ne '' }) | Select-Object -Last 1
  try { return ($line | ConvertFrom-Json) } catch { Fail ($label + ' is not JSON: ' + $text) }
}
function RunExe([string[]]$argv) {
  $out = (& $exe @argv 2>&1 | Out-String).Trim()
  return @{ code = $LASTEXITCODE; text = $out }
}
function Tool([string]$name, [string]$session, [string]$argsJson, [string]$agent) {
  $out = ($argsJson | & $exe tool --agent $agent --name $name --session $session --cwd $root 2>$null | Out-String).Trim()
  if ($LASTEXITCODE -ne 0) { Fail ('tool exit ' + $name) }
  return ($out | ConvertFrom-Json)
}

& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }

$tmp = Join-Path $root ('_build\m5-upgrade-' + $PID)
if (Test-Path -LiteralPath $tmp) { Remove-Item -Recurse -Force -LiteralPath $tmp }
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$env:CONTEXT_MOON_SETUP_HOME = $tmp
$env:CLAUDE_CONFIG_DIR = Join-Path $tmp 'claude'
$env:CODEX_HOME = Join-Path $tmp 'codex'
$env:DSH_HOME = Join-Path $tmp 'dsh'
New-Item -ItemType Directory -Force -Path $env:CLAUDE_CONFIG_DIR, $env:CODEX_HOME, $env:DSH_HOME | Out-Null

Write-Output '=== setup --print ==='
$r = RunExe @('setup', '--print', 'codex')
Check ($r.code -eq 0 -and $r.text -match 'Manual setup for codex' -and $r.text -match 'codex plugin marketplace add') 'setup --print codex prints manual steps'
$r = RunExe @('setup', '--print', 'claude-code', '--json')
$obj = LastJson $r.text 'setup print claude json'
Check ($r.code -eq 0 -and $obj.command -eq 'setup' -and $obj.print.agent -eq 'claude-code' -and @($obj.print.steps).Count -eq 2) 'setup --print claude-code emits JSON steps'
$r = RunExe @('setup', '--print', 'dsh', '--profile', 'm5print', '--json')
$obj = LastJson $r.text 'setup print dsh json'
Check ($r.code -eq 0 -and ($obj.print.steps[0].argv -join ' ') -match 'm5print' -and ($obj.print.steps[0].argv -join ' ') -match 'hosts/dsh') 'setup --print dsh fills the profile and plugin path'
$r = RunExe @('setup', '--print', 'pi')
Check ($r.code -eq 2 -and $r.text -match 'unknown agent: pi') 'setup --print rejects the removed Pi host'
$r = RunExe @('setup', '--print', 'codex', '--agents', 'codex')
Check ($r.code -eq 2) 'setup --print rejects --agents'
Check (-not (Test-Path -LiteralPath (Join-Path $env:CLAUDE_CONFIG_DIR 'plugins\installed_plugins.json'))) 'setup --print changes no host state'

Write-Output '=== upgrade CLI ==='
$r = RunExe @('upgrade', '--agents', 'claude-code', '--dry-run', '--json')
$obj = LastJson $r.text 'upgrade claude preview'
Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.dryRun -eq $true -and $obj.outcome -eq 'preview' -and $obj.agents[0].outcome -eq 'preview') 'upgrade --dry-run previews without changing state'
Check (-not (Test-Path -LiteralPath (Join-Path $env:CLAUDE_CONFIG_DIR 'plugins\installed_plugins.json'))) 'upgrade --dry-run changes no host state'
$r = RunExe @('upgrade', '--agents', 'claude-code', '--json')
Check ($r.code -eq 2) 'upgrade without --yes stops with a usage exit'
$r = RunExe @('upgrade', '--agents', 'claude-code', '--yes', '--json')
$obj = LastJson $r.text 'upgrade claude apply'
Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.outcome -eq 'upgraded' -and $obj.agents[0].outcome -eq 'installed') 'upgrade installs the Claude plugin'
$r = RunExe @('upgrade', '--agents', 'claude-code', '--yes', '--json')
$obj = LastJson $r.text 'upgrade claude second apply'
Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.agents[0].outcome -eq 'updated') 'upgrade refreshes an installed Claude plugin'

$r = RunExe @('upgrade', '--agents', 'codex', '--yes', '--json')
$obj = LastJson $r.text 'upgrade codex apply'
Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.agents[0].outcome -eq 'installed') 'upgrade installs the Codex plugin'
$r = RunExe @('upgrade', '--agents', 'codex', '--yes', '--json')
$obj = LastJson $r.text 'upgrade codex second apply'
Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.agents[0].outcome -eq 'updated') 'upgrade refreshes an installed Codex plugin'

$profile = 'm5upg' + $PID
& dsh $profile --from-default-profile headless --dump-config *> (Join-Path $tmp 'dsh-create.log')
Check ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath (Join-Path $env:DSH_HOME "profiles\$profile\package.json"))) 'isolated DSH profile is created'
$r = RunExe @('upgrade', '--agents', 'dsh', '--profile', $profile, '--yes', '--json')
$obj = LastJson $r.text 'upgrade dsh apply'
Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.agents[0].outcome -eq 'installed') 'upgrade installs the DSH bundle'
$pkg = Get-Content -Raw -LiteralPath (Join-Path $env:DSH_HOME "profiles\$profile\package.json") | ConvertFrom-Json
Check ($pkg.dependencies.'@morning-start/dsh-context-moon' -match 'hosts/dsh' -and @($pkg.dsh.profile.bundles) -contains '@morning-start/dsh-context-moon') 'upgrade leaves the DSH dependency and bundle registered'
$r = RunExe @('upgrade', '--agents', 'dsh', '--profile', $profile, '--yes', '--json')
$obj = LastJson $r.text 'upgrade dsh second apply'
Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.agents[0].outcome -eq 'updated') 'upgrade refreshes an installed DSH bundle'
$r = RunExe @('upgrade', '--agents', 'dsh', '--dry-run', '--json')
Check ($r.code -eq 2) 'upgrade --agents dsh requires --profile'
$r = RunExe @('upgrade', '--agents', 'pi', '--dry-run', '--json')
Check ($r.code -eq 2 -and $r.text -match 'unknown agent: pi') 'upgrade rejects the removed Pi host'

Write-Output '=== upgrade source-root discovery ==='
$outside = Join-Path ([IO.Path]::GetTempPath()) ('context-moon-upgrade-' + $PID)
New-Item -ItemType Directory -Force -Path $outside | Out-Null
$env:CONTEXT_MOON_BIN = $exe
Push-Location $outside
$r = RunExe @('upgrade', '--agents', 'claude-code', '--dry-run', '--json')
Pop-Location
$obj = LastJson $r.text 'upgrade outside repo'
Check ($r.code -eq 0 -and $obj.ok -eq $true -and $obj.dryRun -eq $true) 'upgrade finds the repository from the installed binary path'
Remove-Item -Recurse -Force -LiteralPath $outside

Write-Output '=== ctx_upgrade tool ==='
$toolHome = Join-Path $tmp 'tool-home'
$toolData = Join-Path $toolHome 'data'
$toolClaude = Join-Path $toolHome 'claude'
New-Item -ItemType Directory -Force -Path $toolData, $toolClaude | Out-Null
$env:CONTEXT_MODE_DATA_DIR = $toolData
$env:CONTEXT_MOON_IPC_KEY = ('ipc-upgrade-' + $PID)
$env:CONTEXT_MOON_IDLE_MS = '1800000'
$env:CONTEXT_MOON_BIN = $exe
$env:CLAUDE_CONFIG_DIR = $toolClaude
$list = (& $exe tools --agent dsh 2>$null | Out-String)
Check ($list -match 'ctx_upgrade') 'tool list exposes ctx_upgrade'
$tool = Tool 'ctx_upgrade' 'm5-upgrade-session' '{}' 'claude-code'
Check ($tool.isError -eq $false -and $tool.text -match 'host update' -and $tool.text -match 'claude-code' -and $tool.text -match 'installed') 'ctx_upgrade installs through the tool bridge'
$tool = Tool 'ctx_upgrade' 'm5-upgrade-session' '{"mode":"uninstall"}' 'claude-code'
Check ($tool.isError -eq $false -and $tool.text -match 'host config' -and $tool.text -match 'removed' -and $tool.text -match 'user data kept') 'ctx_upgrade uninstall keeps data unless confirmed'
$tool = Tool 'ctx_upgrade' 'm5-upgrade-session' '{"mode":"uninstall","confirmDelete":true}' 'claude-code'
Check ($tool.isError -eq $false -and $tool.text -match 'purged \[project=true\]') 'ctx_upgrade uninstall deletes data when confirmed'
$tool = Tool 'ctx_upgrade' 'm5-upgrade-session' '{"mode":"bogus"}' 'claude-code'
Check ($tool.isError -eq $true) 'ctx_upgrade rejects unknown modes'

& $rpc shutdown *> $null
Remove-Item -Recurse -Force -LiteralPath $tmp
Write-Output 'M5_UPGRADE_OK'
