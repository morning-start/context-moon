#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\context-moon'),
    [switch]$NoPath
)

$ErrorActionPreference = 'Stop'
$sourceRoot = $PSScriptRoot
$sourceExe = Join-Path $sourceRoot 'context-moon.exe'
$sourceModeExe = Join-Path $sourceRoot 'context-mode.exe'

if (-not (Test-Path -LiteralPath $sourceExe -PathType Leaf)) {
    throw "install: context-moon.exe not found next to install.ps1 in $sourceRoot"
}
foreach ($dir in @('.claude-plugin', 'hosts')) {
    if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot $dir) -PathType Container)) {
        throw "install: missing host resource directory '$dir' in $sourceRoot"
    }
}

$installRoot = [System.IO.Path]::GetFullPath($InstallDir)
$sourceRootFull = [System.IO.Path]::GetFullPath($sourceRoot)
if ($installRoot.TrimEnd('\') -ieq $sourceRootFull.TrimEnd('\')) {
    throw "install: choose an install directory different from the extracted package directory '$sourceRoot'; the portable layout is already usable in place"
}
$binDir = Join-Path $installRoot 'bin'
New-Item -ItemType Directory -Force -Path $binDir | Out-Null

Copy-Item -LiteralPath $sourceExe -Destination (Join-Path $binDir 'context-moon.exe') -Force
if (Test-Path -LiteralPath $sourceModeExe -PathType Leaf) {
    Copy-Item -LiteralPath $sourceModeExe -Destination (Join-Path $binDir 'context-mode.exe') -Force
} else {
    Copy-Item -LiteralPath $sourceExe -Destination (Join-Path $binDir 'context-mode.exe') -Force
}

foreach ($dir in @('.claude-plugin', 'hosts')) {
    $target = Join-Path $installRoot $dir
    if (Test-Path -LiteralPath $target) {
        Remove-Item -LiteralPath $target -Recurse -Force
    }
    Copy-Item -LiteralPath (Join-Path $sourceRoot $dir) -Destination $target -Recurse
}

foreach ($file in @('README.md', 'LICENSE')) {
    $source = Join-Path $sourceRoot $file
    if (Test-Path -LiteralPath $source -PathType Leaf) {
        Copy-Item -LiteralPath $source -Destination (Join-Path $installRoot $file) -Force
    }
}

if (-not $NoPath) {
    $pathEntry = $binDir.TrimEnd('\')
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @()
    if ($userPath) {
        $parts = @($userPath -split ';' | Where-Object { $_ -and $_.Trim() })
    }
    $normalized = @($parts | ForEach-Object { $_.TrimEnd('\') })
    if ($normalized -notcontains $pathEntry) {
        $newPath = (@($pathEntry) + @($parts)) -join ';'
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
    }
    $env:Path = $pathEntry + ';' + $env:Path
}

& (Join-Path $binDir 'context-moon.exe') --version

Write-Host ''
Write-Host "Installed to: $installRoot"
if ($NoPath) {
    Write-Host "PATH not updated. Add this directory to PATH: $binDir"
} else {
    Write-Host 'Open a new terminal, then run:'
}
Write-Host '  context-moon setup --list'
Write-Host '  context-moon setup --repair --agents claude-code --yes'
