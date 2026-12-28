$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root

$versionLine = Select-String -LiteralPath (Join-Path $root 'moon.mod') -Pattern '^version\s*=\s*"([^"]+)"' | Select-Object -First 1
if (-not $versionLine) {
    throw 'package-release: version not found in moon.mod'
}
$version = $versionLine.Matches[0].Groups[1].Value

$binary = Join-Path $root '_build\native\release\build\cmd\context-moon\context-moon.exe'
if (-not (Test-Path -LiteralPath $binary -PathType Leaf)) {
    throw "package-release: native release binary not found at $binary; run 'moon build --release --target native cmd/context-moon' first"
}

$name = "context-moon-v$version-windows-x64"
$stage = Join-Path $root "dist\$name"
if (Test-Path -LiteralPath $stage) {
    Remove-Item -LiteralPath $stage -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $stage | Out-Null

Copy-Item -LiteralPath $binary -Destination (Join-Path $stage 'context-moon.exe')
Copy-Item -LiteralPath $binary -Destination (Join-Path $stage 'context-mode.exe')

foreach ($dir in @('.claude-plugin', 'hosts')) {
    $source = Join-Path $root $dir
    if (-not (Test-Path -LiteralPath $source -PathType Container)) {
        throw "package-release: missing host resource directory $source"
    }
    Copy-Item -LiteralPath $source -Destination (Join-Path $stage $dir) -Recurse
}

Copy-Item -LiteralPath (Join-Path $root 'README.mbt.md') -Destination (Join-Path $stage 'README.md')
Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination (Join-Path $stage 'LICENSE')
Copy-Item -LiteralPath (Join-Path $root 'packaging\windows\install.ps1') -Destination (Join-Path $stage 'install.ps1')

$archive = Join-Path $root "dist\$name.zip"
if (Test-Path -LiteralPath $archive) {
    Remove-Item -LiteralPath $archive -Force
}
Compress-Archive -LiteralPath $stage -DestinationPath $archive

$size = (Get-Item -LiteralPath $archive).Length
Write-Host "created $archive ($size bytes)"
