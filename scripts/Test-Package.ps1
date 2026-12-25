#requires -Version 5.1
<#
.SYNOPSIS
    Install one package from this repository's manifests with winget, run it,
    and remove it again.

.DESCRIPTION
    Runs the same steps a user's machine would go through:

      1. winget validate
      2. winget install --manifest   (after installing -UpgradeFrom and
                                      upgrading from it, when that is given)
      3. every command of the package resolves on PATH in a new process
      4. a smoke test against tests\counter, a small Event-B model
      5. winget list shows the package at the manifest's version
      6. winget uninstall, then the commands and the files are gone

    Installing from a local manifest needs two settings that only an
    administrator can switch on:

        winget settings --enable LocalManifestFiles
        winget settings --enable LocalArchiveMalwareScanOverride

    The second one is for winget's structural check of zip files, which runs
    for local manifests only and rejects the JAR files inside the Java-based
    packages (their directory entries are stored deflated). winget-pkgs' own
    Tools\SandboxTest.ps1 switches it off the same way.

    Used by .github\workflows\ci.yml and by hand on a test machine. Where
    Windows PowerShell refuses to run scripts, start it with

        powershell -ExecutionPolicy Bypass -File scripts\Test-Package.ps1 -Package rossi

    tests\counter is generated from tests\src\Counter.eventb:

        rossi export tests/src --output tests/counter --build

.PARAMETER Package
    rossi, eventb-checker, eventb-animate or rodin.

.PARAMETER Version
    Version directory to test. Default: the newest one.

.PARAMETER UpgradeFrom
    Manifest directory of an older version. It is installed and run first,
    and the tested version is then installed over it with winget upgrade.

.PARAMETER Keep
    Leave the package installed (skips step 6).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('rossi', 'eventb-checker', 'eventb-animate', 'rodin')]
    [string]$Package,
    [string]$Version,
    [string]$UpgradeFrom,
    [switch]$Keep
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$root = Split-Path -Parent $PSScriptRoot
$model = Join-Path $root 'tests\counter'

$packages = @{
    'rossi'          = @{ Name = 'Rossi';         Commands = @('rossi', 'eventb-language-server') }
    'eventb-checker' = @{ Name = 'EventBChecker'; Commands = @('eventb-checker') }
    'eventb-animate' = @{ Name = 'EventBAnimate'; Commands = @('eventb-animate') }
    'rodin'          = @{ Name = 'RodinBundle';   Commands = @('rodin', 'rodinc') }
}
$name = $packages[$Package].Name
$commands = $packages[$Package].Commands
$id = "Rossi.$name"
$packageDir = Join-Path $root "manifests\r\Rossi\$name"

function Write-Step([string]$text) { Write-Host "`n==> $text" -ForegroundColor Cyan }

# Zero-pad every number so that a plain string sort orders 1.9 before 1.10.
function Get-SortKey([string]$version) {
    [regex]::Replace($version, '\d+', { param($m) $m.Value.PadLeft(8, '0') })
}

function Get-ManifestVersion([string]$dir) {
    $line = Get-Content (Join-Path $dir "$id.yaml") | Where-Object { $_ -match '^PackageVersion:' } | Select-Object -First 1
    if (-not $line) { throw "No PackageVersion in $dir\$id.yaml" }
    ($line -replace '^PackageVersion:\s*', '').Trim().Trim("'").Trim('"')
}

# winget writes progress to stderr; it is left alone (redirecting a native
# command's stderr makes Windows PowerShell 5.1 raise an error per line).
function Invoke-Winget {
    param([string[]]$Arguments, [switch]$AllowFailure)
    Write-Host "winget $($Arguments -join ' ')" -ForegroundColor DarkGray
    $output = & winget @Arguments | Out-String
    $code = $LASTEXITCODE
    Write-Host $output.TrimEnd()
    if ($code -ne 0 -and -not $AllowFailure) {
        throw ("winget {0} failed with exit code {1} (0x{1:X8})" -f $Arguments[0], $code)
    }
    $output
}

# A process keeps the PATH it started with; read what a new one would get.
function Update-Path {
    $env:Path = @(
        [Environment]::GetEnvironmentVariable('Path', 'Machine'),
        [Environment]::GetEnvironmentVariable('Path', 'User')
    ) -join ';'
}

function Invoke-Tool {
    param([string]$Command, [string[]]$Arguments, [int[]]$ExpectedExit = @(0))
    Write-Host "$Command $($Arguments -join ' ')" -ForegroundColor DarkGray
    $output = & $Command @Arguments | Out-String
    $code = $LASTEXITCODE
    Write-Host $output.TrimEnd()
    if ($ExpectedExit -notcontains $code) { throw "$Command exited with $code" }
    $output
}

function Assert-Match([string]$text, [string]$pattern, [string]$what) {
    if ($text -notmatch $pattern) { throw "$what`: expected output matching '$pattern'" }
}

function Get-InstallDirectory {
    $base = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    Get-ChildItem -Path $base -Directory -Filter "${id}_*" -ErrorAction SilentlyContinue
}

function Test-Rossi([string]$version) {
    Assert-Match (Invoke-Tool rossi @('--version')) ([regex]::Escape($version)) 'rossi --version'
    Assert-Match (Invoke-Tool eventb-language-server @('--version')) ([regex]::Escape($version)) 'eventb-language-server --version'
    Invoke-Tool rossi @('validate', $model) | Out-Null
    Assert-Match (Invoke-Tool rossi @('fmt', (Join-Path $root 'tests\src\Counter.eventb'))) 'inv1' 'rossi fmt'
}

function Test-EventBChecker([string]$version) {
    Assert-Match (Invoke-Tool eventb-checker @('--version')) ([regex]::Escape("eventb-checker $version")) 'eventb-checker --version'
    Assert-Match (Invoke-Tool eventb-checker @('check', $model)) 'RESULT: VALID' 'eventb-checker check'
}

function Test-EventBAnimate([string]$version) {
    Assert-Match (Invoke-Tool eventb-animate @('--version')) ([regex]::Escape("eventb-animate $version")) 'eventb-animate --version'
    # A real run: unpacks the bundled ProB binary and explores all five states.
    Assert-Match (Invoke-Tool eventb-animate @((Join-Path $model 'Counter.bum'))) 'No invariant violation or deadlock found' 'eventb-animate'
}

# Rodin has no --version. Start it on an empty workspace and take a
# workbench that is still running half a minute later as a pass.
function Test-Rodin([string]$version) {
    $java = Get-Command java -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $java) { throw 'java is not on PATH: the Temurin dependency was not installed' }
    Write-Host "java: $($java.Source)"

    $workspace = Join-Path ([IO.Path]::GetTempPath()) ("rodin-smoke-" + [Guid]::NewGuid().ToString('N'))
    $launcher = (Get-Command rodinc -CommandType Application).Source
    $process = Start-Process -FilePath $launcher -ArgumentList @('-nosplash', '-data', "`"$workspace`"") -PassThru
    try {
        $log = Join-Path $workspace '.metadata\.log'
        $deadline = (Get-Date).AddMinutes(4)
        while (-not (Test-Path (Join-Path $workspace '.metadata')) -and -not $process.HasExited -and (Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 2
        }
        if ($process.HasExited) { throw "rodinc exited with $($process.ExitCode) before creating its workspace" }
        if (-not (Test-Path (Join-Path $workspace '.metadata'))) { throw 'Rodin did not create its workspace within 4 minutes' }
        Start-Sleep -Seconds 30
        if ($process.HasExited) { throw "rodinc exited with $($process.ExitCode) during start-up" }
        Write-Host "Rodin is running (pid $($process.Id)), workspace $workspace"
        if (Test-Path $log) {
            $errors = @(Select-String -Path $log -Pattern '^!ENTRY \S+ 4 ')
            if ($errors.Count -gt 0) {
                Write-Warning "$($errors.Count) error entries in the workspace log:"
                $errors | Select-Object -First 10 | ForEach-Object { Write-Warning $_.Line }
            }
        }
    } finally {
        if (-not $process.HasExited) { & taskkill.exe /PID $process.Id /T /F | Out-Null }
        Start-Sleep -Seconds 2
        Remove-Item -Recurse -Force $workspace -ErrorAction SilentlyContinue
    }
}

function Invoke-SmokeTest([string]$version) {
    switch ($Package) {
        'rossi'          { Test-Rossi $version }
        'eventb-checker' { Test-EventBChecker $version }
        'eventb-animate' { Test-EventBAnimate $version }
        'rodin'          { Test-Rodin $version }
    }
}

# --- pick the manifest ------------------------------------------------------
if (-not $Version) {
    $Version = Get-ChildItem -Path $packageDir -Directory |
        Sort-Object { Get-SortKey $_.Name } | Select-Object -Last 1 -ExpandProperty Name
}
$manifest = Join-Path $packageDir $Version
if (-not (Test-Path $manifest)) { throw "No manifest directory $manifest" }
$packageVersion = Get-ManifestVersion $manifest

Write-Step "$id $packageVersion"
Invoke-Winget @('--version') | Out-Null

Write-Step 'Validate'
# A winget older than the manifests' schema version (GitHub's runners carry
# one) reads them, but warns about the schema URL in the first line of each
# file and exits with "succeeded with warnings". Any other warning is a finding.
$validation = Invoke-Winget @('validate', '--manifest', $manifest) -AllowFailure
$validateCode = $LASTEXITCODE
if ($validateCode -ne 0) {
    $findings = @($validation -split "`r?`n" | Where-Object { $_ -match '^\s*Manifest (Warning|Error):' })
    $other = @($findings | Where-Object { $_ -notmatch 'schema header URL does not match' })
    if ($validateCode -ne -1978335192 -or $findings.Count -eq 0 -or $other.Count -gt 0) {
        throw ("winget validate failed with exit code {0} (0x{0:X8})" -f $validateCode)
    }
    Write-Warning 'This winget is older than the schema version of the manifests; it objects to nothing but the schema URL.'
}

$upgrade = @(
    '--accept-source-agreements', '--accept-package-agreements', '--disable-interactivity',
    '--ignore-local-archive-malware-scan'
)
# With a local manifest winget only lists the dependencies unless it is told
# where to get them from. winget upgrade does not take the option.
$install = $upgrade + @('--dependency-source', 'winget')
if ($UpgradeFrom) {
    $UpgradeFrom = (Resolve-Path $UpgradeFrom).Path
    $previous = Get-ManifestVersion $UpgradeFrom
    Write-Step "Install $previous"
    Invoke-Winget (@('install', '--manifest', $UpgradeFrom) + $install) | Out-Null

    # Use the old version before replacing it, so the upgrade meets what a
    # real one does: Rodin fills its install directory with caches on first
    # start. A failure here is the old version's and only reported.
    Write-Step "Run $previous"
    Update-Path
    try { Invoke-SmokeTest $previous } catch { Write-Warning "$previous`: $($_.Exception.Message)" }

    Write-Step "Upgrade to $packageVersion"
    Invoke-Winget (@('upgrade', '--manifest', $manifest) + $upgrade) | Out-Null
} else {
    Write-Step 'Install'
    Invoke-Winget (@('install', '--manifest', $manifest) + $install) | Out-Null
}

Write-Step 'Commands on PATH'
Update-Path
foreach ($command in $commands) {
    $found = Get-Command $command -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $found) { throw "'$command' is not on PATH after the install" }
    Write-Host "$command -> $($found.Source)"
}

Write-Step 'Smoke test'
Invoke-SmokeTest $packageVersion

Write-Step 'winget list'
# winget list and uninstall open every source, the Store's included; on a
# fresh account they stop at its terms unless those are accepted here.
$listed = Invoke-Winget @('list', '--id', $id, '--accept-source-agreements', '--disable-interactivity')
Assert-Match $listed ([regex]::Escape($packageVersion)) 'winget list'

if ($Keep) {
    Write-Step "Kept $id $packageVersion installed"
    return
}

Write-Step 'Uninstall'
Invoke-Winget @('uninstall', '--manifest', $manifest, '--accept-source-agreements', '--disable-interactivity') | Out-Null
Update-Path
foreach ($command in $commands) {
    if (Get-Command $command -CommandType Application -ErrorAction SilentlyContinue) {
        throw "'$command' is still on PATH after the uninstall"
    }
}
$left = @(Get-InstallDirectory)
if ($left.Count -gt 0) {
    $files = @(Get-ChildItem -Path $left.FullName -Recurse -File -ErrorAction SilentlyContinue)
    throw "The uninstall left $($files.Count) files in $($left.FullName -join ', ')"
}
# winget 1.29 keeps the PATH entry of a package whose commands sit at the top
# of the zip when it could not create symlinks for them (no Developer Mode,
# not elevated). The directory is gone, so the entry is dead; say so and go on.
$prefix = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages\${id}_"
$stale = @([Environment]::GetEnvironmentVariable('Path', 'User') -split ';' |
    Where-Object { $_ -and $_.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) })
foreach ($entry in $stale) { Write-Warning "winget left a dead PATH entry: $entry" }

Write-Step "OK: $id $packageVersion"
