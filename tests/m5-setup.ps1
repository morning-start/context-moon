$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$exe = Join-Path $root '_build\native\debug\build\cmd\context-moon\context-moon.exe'
function Fail([string]$msg) { Write-Output ('FAIL: ' + $msg); exit 1 }
function Check([bool]$cond, [string]$name) { if ($cond) { Write-Output ('PASS ' + $name) } else { Fail $name } }
function Snapshot([string]$dir) {
  $files = Get-ChildItem -Path $dir -Recurse -Force -File -ErrorAction SilentlyContinue | Sort-Object FullName
  $lines = foreach ($f in $files) {
    $rel = $f.FullName.Substring($dir.Length)
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $f.FullName).Hash
    $rel + '|' + $hash
  }
  return ($lines -join "`n")
}
function RunCapture([string[]]$argv) {
  $out = (& $exe @argv 2>&1 | Out-String).Trim()
  return @{ text = $out; code = $LASTEXITCODE }
}

& moon build --target native cmd/context-moon *> $null
if ($LASTEXITCODE -ne 0) { Fail 'build' }

$homeDir = Join-Path $root ('_build\m5-setup-home-' + $PID)
$emptyDir = Join-Path $root ('_build\m5-setup-empty-' + $PID)
if (Test-Path $homeDir) { Remove-Item -Recurse -Force $homeDir }
if (Test-Path $emptyDir) { Remove-Item -Recurse -Force $emptyDir }
foreach ($d in @('.claude', '.codex', '.pi\agent', '.dsh\profiles\desktop', '.dsh\profiles\acp')) {
  New-Item -ItemType Directory -Force -Path (Join-Path $homeDir $d) | Out-Null
}
New-Item -ItemType Directory -Force -Path $emptyDir | Out-Null

# Fixtures: legacy entries, current entries, and a multi-profile DSH home.
Set-Content -Path (Join-Path $homeDir '.claude\settings.json') -Encoding UTF8 -Value '{"hooks":{"PreToolUse":[{"command":"npx context-mode hook"}]}}'
$codexConfig = @'
[mcp_servers.context-mode]
command = "context-moon"
args = ["mcp", "--agent", "codex"]
'@
Set-Content -Path (Join-Path $homeDir '.codex\config.toml') -Encoding UTF8 -Value $codexConfig
Set-Content -Path (Join-Path $homeDir '.pi\agent\settings.json') -Encoding UTF8 -Value '{"packages":["context-mode"]}'
Set-Content -Path (Join-Path $homeDir '.dsh\profiles\desktop\package.json') -Encoding UTF8 -Value '{"dependencies":{"@context-moon/dsh-plugin":"link:E:/context-moon/hosts/dsh"}}'
Set-Content -Path (Join-Path $homeDir '.dsh\profiles\acp\package.json') -Encoding UTF8 -Value '{"dependencies":{"context-mode":"1.0.0"}}'

$env:CONTEXT_MOON_SETUP_HOME = $homeDir
$env:DSH_HOME = Join-Path $homeDir '.dsh'
$env:CODEX_HOME = Join-Path $homeDir '.codex'
$before = Snapshot $homeDir

Write-Output '=== setup --list ==='
$r = RunCapture @('setup', '--list')
Check ($r.code -eq 0 -and $r.text -match 'claude-code' -and $r.text -match 'codex' -and $r.text -match 'pi' -and $r.text -match 'dsh') 'setup --list lists the four first-class hosts'
$r = RunCapture @('setup', '--list', '--json')
$listJson = $null
try { $listJson = $r.text | ConvertFrom-Json } catch { Fail ('setup --list --json is invalid JSON: ' + $r.text) }
Check ($r.code -eq 0 -and @($listJson.agents).Count -eq 4 -and @($listJson.agents | Where-Object { $_.id -eq 'claude-code' -and $_.hooks -eq 'package' -and $_.installMode -eq 'marketplace' }).Count -eq 1) 'setup --list --json has the compatibility shape'
Check ($r.text -notmatch 'context-mode entries') 'setup --list does not apply changes'

Write-Output '=== setup --dry-run detection ==='
$r = RunCapture @('setup', '--dry-run', '--json')
$dry = $null
try { $dry = $r.text | ConvertFrom-Json } catch { Fail ('setup --dry-run --json is invalid JSON: ' + $r.text) }
$byId = @{}
foreach ($a in $dry.agents) { $byId[$a.id] = $a }
Check ($r.code -eq 0 -and $dry.command -eq 'setup' -and $dry.dryRun -eq $true -and $dry.readOnly -eq $true -and @($dry.changes).Count -eq 0) 'dry-run JSON is explicitly read-only'
Check ($byId['claude-code'].legacy -eq $true -and $byId['claude-code'].configs[0].path -match 'settings\.json') 'claude-code legacy config is detected'
Check ($byId['codex'].current -eq $true -and $byId['codex'].legacy -eq $false) 'codex current context-moon config is detected'
Check ($byId['pi'].legacy -eq $true) 'pi legacy config is detected'
Check (@($byId['dsh'].configs).Count -eq 2 -and $byId['dsh'].current -eq $true -and $byId['dsh'].legacy -eq $true) 'dsh scans multiple profiles and aggregates current/legacy'
$r = RunCapture @('setup', '--dry-run', '--json', '--agents', 'codex')
$filtered = $r.text | ConvertFrom-Json
Check ($r.code -eq 0 -and @($filtered.agents).Count -eq 1 -and $filtered.agents[0].id -eq 'codex') '--agents filters the report'
$r = RunCapture @('setup', '--dry-run')
Check ($r.code -eq 0 -and $r.text -match 'setup dry-run \(read-only' -and $r.text -match 'claude-code' -and $r.text -match 'current=no') 'setup dry-run human output reports configs'

Write-Output '=== setup safety and errors ==='
$r = RunCapture @('setup', '--dry-run', '--agents', 'no-such-host')
Check ($r.code -eq 2 -and $r.text -match 'unknown agent') 'unknown --agents id exits 2'
$r = RunCapture @('setup', '--json')
Check ($r.code -eq 2 -and $r.text -match 'use --list, --dry-run, --repair, --remove or --print') 'bare setup requires an explicit mode'
$r = RunCapture @('setup')
Check ($r.code -eq 2 -and $r.text -match 'use --list, --dry-run, --repair, --remove or --print') 'bare setup refuses to write'
$r = RunCapture @('setup', '--help')
Check ($r.code -eq 0 -and $r.text -match 'Read-only host detection' -and $r.text -match '--repair') 'setup --help is available'
$r = RunCapture @('setup', '--list', '--dry-run')
Check ($r.code -eq 2 -and $r.text -match 'choose exactly one of --list, --dry-run, --repair, --remove or --print') 'conflicting read-only modes are rejected'
$after = Snapshot $homeDir
Check ($before -eq $after) 'read-only setup did not modify or create config files'
Check (-not (Test-Path (Join-Path $homeDir '.claude\plugins\installed_plugins.json'))) 'missing config files were not created'

Write-Output '=== empty home ==='
$env:CONTEXT_MOON_SETUP_HOME = $emptyDir
$env:DSH_HOME = Join-Path $emptyDir '.dsh'
$env:CODEX_HOME = Join-Path $emptyDir '.codex'
$r = RunCapture @('setup', '--dry-run', '--json')
$empty = $r.text | ConvertFrom-Json
$anyDetected = @($empty.agents | Where-Object { $_.detected }).Count
Check ($r.code -eq 0 -and $anyDetected -eq 0 -and @($empty.agents | ForEach-Object { $_.configs }).Count -eq 0) 'empty home reports no hosts or configs'
Check (-not (Get-ChildItem -Path $emptyDir -Force -ErrorAction SilentlyContinue)) 'empty home stayed empty'
$env:CONTEXT_MOON_SETUP_HOME = $homeDir

Remove-Item -Recurse -Force $homeDir -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force $emptyDir -ErrorAction SilentlyContinue
Write-Output 'M5_SETUP_OK'
