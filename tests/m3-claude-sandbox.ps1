$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$claudeCmd = Get-Command claude -ErrorAction SilentlyContinue
if (-not $claudeCmd) {
  Write-Output 'SKIP claude not found on PATH'
  Write-Output 'M3_CLAUDE_SANDBOX_SKIP'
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

$tmp = Join-Path $root ('_build\claude-sandbox-' + $PID)
$project = Join-Path $tmp 'project'
if (Test-Path -LiteralPath $tmp) { Remove-Item -Recurse -Force -LiteralPath $tmp }
New-Item -ItemType Directory -Force -Path $project | Out-Null
$plugin = Join-Path $root 'hosts\claude-code'
$realClaudeDir = Join-Path $env:USERPROFILE '.claude'
$realClaudeSettings = Join-Path $realClaudeDir 'settings.json'
$realClaudeJson = Join-Path $env:USERPROFILE '.claude.json'
$beforeReal = (DirListing $realClaudeDir) + "`n--settings--`n" + (HashOrMissing $realClaudeSettings) + "`n--claude-json--`n" + (HashOrMissing $realClaudeJson)

$env:CLAUDE_CONFIG_DIR = $tmp
$env:CONTEXT_MODE_DATA_DIR = Join-Path $tmp 'ctx'
$env:CONTEXT_MOON_IPC_KEY = 'claude-sandbox-' + $PID
try {
  Push-Location $project
  try {
    Write-Output '=== plugin validate ==='
    $raw = (& $claude plugin validate $plugin --json 2>$null | Out-String).Trim()
    $code = $LASTEXITCODE
    $val = $null
    try { $val = $raw | ConvertFrom-Json } catch { Fail ('plugin validate --json is not JSON: ' + $raw) }
    $hookCount = @($val.provides.hooks).Count
    $mcpCount = @($val.provides.mcpServers).Count
    $hookCommandsOk = @($val.provides.hooks | Where-Object { $_.command -ne 'context-moon hook --agent claude-code' }).Count -eq 0
    Check ($code -eq 0 -and $val.success -eq $true -and $hookCount -eq 5 -and $mcpCount -eq 1 -and $hookCommandsOk) 'plugin validates with 5 hooks and 1 MCP server'

    Write-Output '=== plugin details via --plugin-dir ==='
    $out = (& $claude --plugin-dir $plugin plugin details context-mode 2>&1 | Out-String).Trim()
    Check ($LASTEXITCODE -eq 0 -and $out -match 'context-mode 0\.1\.0' -and $out -match 'Source: context-mode@inline' -and $out -match 'Hooks \(5\)' -and $out -match 'MCP servers \(1\)') 'local plugin loads for one session and exposes its inventory'

    Write-Output '=== plugin MCP registration ==='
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
    $out = (& $claude --plugin-dir $plugin mcp list 2>&1 | Out-String).Trim()
    Check ($LASTEXITCODE -eq 0 -and $out -match 'plugin:context-mode:context-mode' -and $out -match 'context-moon mcp --agent claude-code' -and $out -match 'Connected' -and $out -notmatch 'Not checked') 'plugin MCP server is registered and connects in the isolated environment'

    Write-Output '=== plugin-dir is not installed ==='
    $raw = (& $claude plugin list --json 2>$null | Out-String).Trim()
    $plugins = $null
    try { $plugins = $raw | ConvertFrom-Json } catch { Fail ('plugin list --json is not JSON: ' + $raw) }
    $inline = @($plugins | Where-Object { $_.id -like 'context-mode@*' })
    Check ($inline.Count -eq 0) 'plugin-dir load does not install context-mode into the isolated config'

    $tempJson = Join-Path $tmp '.claude.json'
    Check (Test-Path -LiteralPath $tempJson) 'CLAUDE_CONFIG_DIR is used for the temporary config'
  } finally {
    Pop-Location
  }
} finally {
  $afterReal = (DirListing $realClaudeDir) + "`n--settings--`n" + (HashOrMissing $realClaudeSettings) + "`n--claude-json--`n" + (HashOrMissing $realClaudeJson)
  if ($beforeReal -ne $afterReal) {
    Write-Output 'FAIL: real ~/.claude or ~/.claude.json changed during the isolated test'
    Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
    exit 1
  }
  Write-Output 'PASS real Claude config is unchanged'
}
Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
Write-Output 'M3_CLAUDE_SANDBOX_OK'
