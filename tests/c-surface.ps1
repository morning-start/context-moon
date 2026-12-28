$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$baselinePath = Join-Path $PSScriptRoot 'c-surface.json'
$baseline = Get-Content -LiteralPath $baselinePath -Raw | ConvertFrom-Json

$ignoreDirs = @($baseline.ignore_dirs)
$exempt = @($baseline.exempt)
$expected = @{}
$baseline.files.PSObject.Properties | ForEach-Object {
  $expected[$_.Name] = [int]$_.Value
}

$actual = @{}
$all = Get-ChildItem -LiteralPath $root -Recurse -Filter '*.c' -File
foreach ($file in $all) {
  $rel = $file.FullName.Substring($root.Length + 1).Replace('\', '/')
  $parts = $rel.Split('/')
  $ignored = $false
  foreach ($dir in $ignoreDirs) {
    if ($parts -contains $dir) { $ignored = $true; break }
  }
  if ($ignored) { continue }
  if ($exempt -contains $rel) { continue }
  $actual[$rel] = (Get-Content -LiteralPath $file.FullName).Count
}

$failed = $false
foreach ($name in ($actual.Keys | Sort-Object)) {
  $count = [int]$actual[$name]
  if (-not $expected.ContainsKey($name)) {
    Write-Output ("FAIL new C file: {0} ({1} lines)" -f $name, $count)
    $failed = $true
    continue
  }
  $limit = [int]$expected[$name]
  if ($count -gt $limit) {
    Write-Output ("FAIL C file grew: {0} is {1} lines, limit {2}" -f $name, $count, $limit)
    $failed = $true
  } else {
    Write-Output ("PASS {0} {1}/{2}" -f $name, $count, $limit)
  }
}

foreach ($name in ($expected.Keys | Sort-Object)) {
  if (-not $actual.ContainsKey($name)) {
    Write-Output ("FAIL stale C baseline entry: {0}" -f $name)
    $failed = $true
  }
}

if ($failed) {
  exit 1
}
Write-Output 'C_SURFACE_OK'
