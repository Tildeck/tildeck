<#
.SYNOPSIS
    Build and run the Tildeck Windows desktop client.

.DESCRIPTION
    Flutter cannot build Windows desktop apps from WSL or Linux, so this is the
    one workflow script that runs on Windows itself (PowerShell 7 or Windows
    PowerShell 5.1). Everything else runs in WSL with Docker.

      scripts\windows.ps1           run the client in debug mode (hot reload)
      scripts\windows.ps1 run       the same
      scripts\windows.ps1 build     release build into out\windows\
      scripts\windows.ps1 package   zip and installer from out\windows\ into out\
      scripts\windows.ps1 test      the Windows-only tests (integration_test\)
      scripts\windows.ps1 check     only check the prerequisites

    Requires Flutter on PATH (the same version as the toolchain pin in
    scripts\toolchain\Dockerfile) and Visual Studio or Build Tools with the
    "Desktop development with C++" workload.

.EXAMPLE
    pwsh -File scripts\windows.ps1 build
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('run', 'build', 'package', 'test', 'check')]
    [string]$Command = 'run'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Root = Split-Path -Parent $PSScriptRoot
$App = Join-Path $Root 'app'

function Write-Step([string]$Message) { Write-Host $Message -ForegroundColor Cyan }
function Stop-WithError([string]$Message) {
    Write-Host $Message -ForegroundColor Red
    exit 1
}

# The Flutter version every other build uses, from the toolchain pin.
function Get-PinnedFlutterVersion {
    $pins = Get-Content (Join-Path $Root 'scripts\toolchain\Dockerfile')
    foreach ($line in $pins) {
        if ($line -match '^FROM ghcr\.io/cirruslabs/flutter:([0-9.]+)@\S+ AS flutter$') { return $Matches[1] }
    }
    Stop-WithError 'No Flutter pin found in scripts\toolchain\Dockerfile.'
}

function Test-Prerequisites {
    $problems = @()

    $flutter = Get-Command flutter -ErrorAction SilentlyContinue
    if (-not $flutter) {
        $problems += 'Flutter is not installed or not on PATH. Install it from https://docs.flutter.dev/get-started/install/windows/desktop and reopen the terminal.'
    }
    elseif ($flutter.Source -match ' ') {
        # Flutter's native build hooks run the SDK's dart.exe unquoted, so the
        # build fails with "'C:\Users\First' is not recognized".
        $problems += "Flutter is installed under a path with a space ($(Split-Path (Split-Path $flutter.Source))). Move it to a path without spaces, for example C:\src\flutter, and update PATH."
    }

    # Visual Studio or Build Tools with the C++ desktop toolchain. vswhere
    # ships with every Visual Studio installer.
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $vcTools = $null
    if (Test-Path $vswhere) {
        $vcTools = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    }
    if (-not $vcTools) {
        $problems += 'Visual Studio build tools with the "Desktop development with C++" workload are missing. Install them from https://visualstudio.microsoft.com/visual-cpp-build-tools/ and select that workload.'
    }

    if ($problems.Count -gt 0) {
        Write-Host 'The Windows client cannot be built on this machine:' -ForegroundColor Red
        foreach ($problem in $problems) { Write-Host "  - $problem" -ForegroundColor Red }
        exit 1
    }

    $pinned = Get-PinnedFlutterVersion
    $installed = (& flutter --version --machine | ConvertFrom-Json).frameworkVersion
    if ($installed -ne $pinned) {
        Write-Host "Warning: Flutter $installed is installed; the other builds use $pinned. Results may differ." -ForegroundColor Yellow
    }
    Write-Step "Prerequisites OK: Flutter $installed, C++ tools at $vcTools"
}

function Invoke-Flutter([string[]]$Arguments) {
    & flutter @Arguments
    if ($LASTEXITCODE -ne 0) { Stop-WithError "flutter $($Arguments -join ' ') failed (exit $LASTEXITCODE)." }
}

function New-Package([string]$Version) {
    $source = Join-Path $Root 'out\windows'
    if (-not (Test-Path (Join-Path $source 'tildeck.exe'))) { Stop-WithError 'Nothing to package. Run scripts\windows.ps1 build first.' }
    $iscc = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe')
        (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $iscc) { Stop-WithError 'Inno Setup 6 is missing. Install it from https://jrsoftware.org/isdl.php.' }

    $out = Join-Path $Root 'out'
    Compress-Archive -Path (Join-Path $source '*') -DestinationPath (Join-Path $out "tildeck-$Version-windows-x64.zip") -Force
    & $iscc '/Qp' "/DVersion=$Version" "/DSourceDir=$source" "/DOutputDir=$out" (Join-Path $App 'windows\installer\tildeck.iss')
    if ($LASTEXITCODE -ne 0) { Stop-WithError "The installer could not be built (exit $LASTEXITCODE)." }
    Write-Step "Packaged tildeck-$Version-windows-x64.zip and tildeck-$Version-windows-x64-setup.exe in $out"
}

$Version = (Get-Content (Join-Path $Root 'VERSION') -Raw).Trim()
if ($Command -eq 'package') {
    New-Package $Version
    exit 0
}

Test-Prerequisites
if ($Command -eq 'check') { exit 0 }

Push-Location $App
try {
    # The committed pubspec.lock must be current, as in every other build.
    Invoke-Flutter @('pub', 'get', '--enforce-lockfile')
    switch ($Command) {
        'run' {
            Write-Step "Running the Windows client (version $Version, debug) ..."
            Invoke-Flutter @('run', '-d', 'windows')
        }
        'build' {
            Write-Step "Building the Windows client (version $Version, release) ..."
            Invoke-Flutter @('build', 'windows', '--release', "--build-name=$Version")
            $out = Join-Path $Root 'out\windows'
            if (Test-Path $out) { Remove-Item -Recurse -Force $out }
            Copy-Item -Recurse (Join-Path $App 'build\windows\x64\runner\Release') $out
            Write-Step "Built $out\tildeck.exe"
        }
        'test' {
            # What only Windows can show, such as local terminals over ConPTY.
            Write-Step 'Running the Windows tests ...'
            # One file per run: started together, the second launch of the
            # app can fail while the first is still closing.
            foreach ($file in Get-ChildItem (Join-Path $App 'integration_test') -Filter '*_test.dart' | Sort-Object Name) {
                Invoke-Flutter @('test', "integration_test/$($file.Name)", '-d', 'windows')
            }
        }
    }
}
finally {
    Pop-Location
}
