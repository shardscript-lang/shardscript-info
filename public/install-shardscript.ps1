#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Installs the ShardScript toolchain and, when available, the LSP server.

.DESCRIPTION
    Downloads the latest ShardScript toolchain release (interpreter, core library,
    framework libraries, and headers) for the selected Windows target and extracts
    it into %ProgramFiles%\ShardScript. When the shardscript-lsp repository has a
    published release, the LSP server is installed into the lsp subdirectory.
    The script creates the SS_PATH and SHARDSCRIPT machine environment variables,
    both pointing at the installation directory.

    Release assets are expected to follow the repository naming convention:
    toolchain: shardscript-<tag>-<target>.zip
    LSP:       shardscript-lsp-<tag>-<target>.zip
    The generic shardscript-lsp-<tag>.zip name is accepted as a fallback.

    The script must run as Administrator because it writes to %ProgramFiles% and
    updates machine-level environment variables.

.PARAMETER InstallDir
    Directory where ShardScript will be installed. Defaults to %ProgramFiles%\ShardScript.

.PARAMETER Target
    Release target to install: windows-x64-msvc for MSVC/clang-cl, or
    windows-x64-itanium for MinGW-w64/clang. Defaults to windows-x64-msvc.

.PARAMETER AddToPath
    When set, appends the installation directory and the LSP directory to the
    machine PATH so shard.exe and the LSP server are available from any prompt.

.PARAMETER Version
    Specific toolchain release tag to install (for example, "v0.7"). When omitted,
    the latest non-prerelease tag is fetched from the GitHub API.

.PARAMETER LspVersion
    Specific LSP release tag to install. When omitted, the latest LSP release is
    fetched; when the LSP repository has no release yet, installation is skipped.

.PARAMETER SkipLsp
    Do not install the LSP server.

.EXAMPLE
    .\install-shardscript.ps1

.EXAMPLE
    .\install-shardscript.ps1 -InstallDir "C:\Tools\ShardScript" -AddToPath

.EXAMPLE
    .\install-shardscript.ps1 -Target windows-x64-itanium -AddToPath

.EXAMPLE
    .\install-shardscript.ps1 -Version v0.7 -SkipLsp
#>
param(
    [string]$InstallDir = "$env:ProgramFiles\ShardScript",
    [ValidateSet("windows-x64-msvc", "windows-x64-itanium")]
    [string]$Target = "windows-x64-msvc",
    [switch]$AddToPath,
    [string]$Version = "",
    [string]$LspVersion = "",
    [switch]$SkipLsp
)

$ErrorActionPreference = "Stop"

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$ToolchainRepository = "shardscript-lang/ShardScript"
$LspRepository = "shardscript-lang/shardscript-lsp"

function Write-Info
{
    param([string]$Message)
    Write-Host "[ShardScript] $Message" -ForegroundColor Cyan
}

function Write-Success
{
    param([string]$Message)
    Write-Host "[ShardScript] $Message" -ForegroundColor Green
}

function Write-WarningLine
{
    param([string]$Message)
    Write-Host "[ShardScript] $Message" -ForegroundColor Yellow
}

function Get-LatestReleaseTag
{
    param([string]$Repository)

    $apiUrl = "https://api.github.com/repos/$Repository/releases/latest"
    try
    {
        $release = Invoke-RestMethod -Uri $apiUrl -UseBasicParsing
        return $release.tag_name
    }
    catch
    {
        return $null
    }
}

function Add-MachinePathEntry
{
    param([string]$Directory)

    $currentPath = [System.Environment]::GetEnvironmentVariable("Path", [System.EnvironmentVariableTarget]::Machine)
    $pathEntries = $currentPath -split ';' | Where-Object { $_ -ne "" }

    if ($pathEntries -notcontains $Directory)
    {
        $newPath = "$currentPath;$Directory"
        [System.Environment]::SetEnvironmentVariable("Path", $newPath, [System.EnvironmentVariableTarget]::Machine)
        Write-Success "Added $Directory to machine PATH"
    }
    else
    {
        Write-WarningLine "$Directory is already present in machine PATH"
    }
}

function Install-LspServer
{
    $ResolvedLspTag = $LspVersion
    if ([string]::IsNullOrWhiteSpace($ResolvedLspTag))
    {
        $ResolvedLspTag = Get-LatestReleaseTag $LspRepository
    }

    if ([string]::IsNullOrWhiteSpace($ResolvedLspTag))
    {
        Write-WarningLine "No published LSP release found for $LspRepository yet. Skipping the LSP server."
    }
    else
    {
        Write-Info "Installing LSP release $ResolvedLspTag ..."

        $lspAssetCandidates = @(
            "shardscript-lsp-$ResolvedLspTag-$Target.zip",
            "shardscript-lsp-$ResolvedLspTag.zip"
        )
        $lspZip = Join-Path $env:TEMP "shardscript-lsp-$ResolvedLspTag.zip"
        $downloadedLspAsset = $null

        foreach ($lspAsset in $lspAssetCandidates)
        {
            $lspDownloadUrl = "https://github.com/$LspRepository/releases/download/$ResolvedLspTag/$lspAsset"
            try
            {
                Invoke-WebRequest -Uri $lspDownloadUrl -OutFile $lspZip -UseBasicParsing
                $downloadedLspAsset = $lspAsset
                break
            }
            catch
            {
                Remove-Item -Path $lspZip -Force -ErrorAction SilentlyContinue
            }
        }

        if ([string]::IsNullOrWhiteSpace($downloadedLspAsset))
        {
            Write-WarningLine "No LSP release asset was found for target $Target. Skipping the LSP server."
        }
        else
        {
            $lspTempDir = Join-Path $env:TEMP ("shardscript-lsp-" + [Guid]::NewGuid().ToString("N"))
            $lspInstallDir = Join-Path $InstallDir "lsp"

            try
            {
                New-Item -ItemType Directory -Path $lspTempDir -Force | Out-Null
                Expand-Archive -Path $lspZip -DestinationPath $lspTempDir -Force

                if (Test-Path $lspInstallDir)
                {
                    Remove-Item -Path $lspInstallDir -Recurse -Force
                }
                New-Item -ItemType Directory -Path $lspInstallDir -Force | Out-Null
                Copy-Item -Path (Join-Path $lspTempDir "*") -Destination $lspInstallDir -Recurse -Force

                $lspExe = Get-ChildItem -Path $lspInstallDir -Recurse -File -Filter "shardscript-lsp.exe" |
                    Select-Object -First 1

                if (-not $lspExe)
                {
                    $lspExe = Get-ChildItem -Path $lspInstallDir -Recurse -File -Filter "shard-lsp.exe" |
                        Select-Object -First 1
                }

                if (-not $lspExe)
                {
                    Write-WarningLine "The LSP archive did not contain a shardscript-lsp.exe executable."
                }
                else
                {
                    Write-Success "Installed LSP server at $($lspExe.FullName)"

                    if ($AddToPath)
                    {
                        Add-MachinePathEntry (Split-Path $lspExe.FullName -Parent)
                    }
                }
            }
            finally
            {
                Remove-Item -Path $lspZip -Force -ErrorAction SilentlyContinue
                Remove-Item -Path $lspTempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

$InstallDir = [System.IO.Path]::GetFullPath($InstallDir)
if ($InstallDir -eq [System.IO.Path]::GetPathRoot($InstallDir))
{
    Write-Error "InstallDir must not be a filesystem root."
    exit 1
}

$currentPrincipal = New-Object Security.Principal.WindowsPrincipal(
    [Security.Principal.WindowsIdentity]::GetCurrent()
)
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
{
    Write-Error "This installer must run as Administrator. Right-click PowerShell and select 'Run as administrator'."
    exit 1
}

if ([string]::IsNullOrWhiteSpace($Version))
{
    $ReleaseTag = Get-LatestReleaseTag $ToolchainRepository
    if ([string]::IsNullOrWhiteSpace($ReleaseTag))
    {
        Write-Error "Failed to query the latest ShardScript release from GitHub. You can pass a specific -Version to skip this check."
        exit 1
    }

    Write-Info "Latest toolchain release is $ReleaseTag"
}
else
{
    $ReleaseTag = $Version
    Write-Info "Installing requested toolchain release $ReleaseTag"
}

# Target-specific assets are used from v0.7 onward. Older releases published
# platform-only names, which stay available as a fallback for pinned versions.
$ToolchainAssetCandidates = @(
    "shardscript-$ReleaseTag-$Target.zip",
    "shardscript-$ReleaseTag-windows.zip"
)
$TempZip = Join-Path $env:TEMP "shardscript-$ReleaseTag.zip"
$DownloadedToolchainAsset = $null

if (Test-Path $InstallDir)
{
    Write-WarningLine "Replacing existing toolchain files in $InstallDir"
}
else
{
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    Write-Info "Created installation directory: $InstallDir"
}

foreach ($ToolchainAsset in $ToolchainAssetCandidates)
{
    $DownloadUrl = "https://github.com/$ToolchainRepository/releases/download/$ReleaseTag/$ToolchainAsset"
    Write-Info "Downloading $ToolchainAsset from GitHub ..."
    try
    {
        Invoke-WebRequest -Uri $DownloadUrl -OutFile $TempZip -UseBasicParsing
        $DownloadedToolchainAsset = $ToolchainAsset
        break
    }
    catch
    {
        Remove-Item -Path $TempZip -Force -ErrorAction SilentlyContinue
    }
}

if ([string]::IsNullOrWhiteSpace($DownloadedToolchainAsset))
{
    Write-Error "Failed to download a toolchain archive for release '$ReleaseTag'. Tried: $($ToolchainAssetCandidates -join ', ')"
    exit 1
}

$archiveSize = (Get-Item $TempZip).Length
if ($archiveSize -eq 0)
{
    Remove-Item -Path $TempZip -Force -ErrorAction SilentlyContinue
    Write-Error "Downloaded archive is empty."
    exit 1
}
Write-Info "Downloaded $archiveSize bytes to $TempZip"

$TempStage = Join-Path $env:TEMP ("shardscript-toolchain-" + [Guid]::NewGuid().ToString("N"))

try
{
    New-Item -ItemType Directory -Path $TempStage -Force | Out-Null
    Write-Info "Extracting toolchain to staging ..."
    Expand-Archive -Path $TempZip -DestinationPath $TempStage -Force

    $stagedShard = Join-Path $TempStage "shard.exe"
    if (-not (Test-Path $stagedShard))
    {
        throw "The archive did not contain shard.exe."
    }

    Write-Info "Installing toolchain files into $InstallDir ..."

    # Replace only installer-managed toolchain paths. The lsp directory and any
    # unrelated files in the install directory are left in place.
    $managedPaths = @(
        (Join-Path $InstallDir "shard.exe"),
        (Join-Path $InstallDir "libShardScript.dll"),
        (Join-Path $InstallDir "license.md"),
        (Join-Path $InstallDir "system"),
        (Join-Path $InstallDir "include"),
        (Join-Path $InstallDir "third-party"),
        (Join-Path $InstallDir "lib")
    )

    foreach ($managedPath in $managedPaths)
    {
        if (Test-Path $managedPath)
        {
            Remove-Item -Path $managedPath -Recurse -Force
        }
    }

    Copy-Item -Path (Join-Path $TempStage "*") -Destination $InstallDir -Recurse -Force
}
catch
{
    Write-Error "Failed to replace the installed toolchain. Close any running ShardScript processes and retry. $($_.Exception.Message)"
    exit 1
}
finally
{
    Remove-Item -Path $TempZip -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $TempStage -Recurse -Force -ErrorAction SilentlyContinue
}

$shardExe = Join-Path $InstallDir "shard.exe"
if (-not (Test-Path $shardExe))
{
    Write-Error "Installation appears incomplete: shard.exe was not found at $shardExe"
    exit 1
}
Write-Success "Installed interpreter at $shardExe"

if (-not $SkipLsp)
{
    try
    {
        Install-LspServer
    }
    catch
    {
        Write-WarningLine "LSP installation failed: $($_.Exception.Message)"
    }
}
else
{
    Write-Info "Skipping the LSP server because -SkipLsp was set."
}

[System.Environment]::SetEnvironmentVariable("SHARDSCRIPT", $InstallDir, [System.EnvironmentVariableTarget]::Machine)
[System.Environment]::SetEnvironmentVariable("SS_PATH", $InstallDir, [System.EnvironmentVariableTarget]::Machine)
$env:SHARDSCRIPT = $InstallDir
$env:SS_PATH = $InstallDir
Write-Success "Set SS_PATH=$InstallDir (Machine scope)"
Write-Success "Set SHARDSCRIPT=$InstallDir (Machine scope)"

if ($AddToPath)
{
    Add-MachinePathEntry $InstallDir
}

Write-Success "ShardScript $ReleaseTag installed successfully."
Write-Info "Open a new PowerShell or Command Prompt window to use the updated environment variables."

if (-not $AddToPath)
{
    Write-Info "Tip: run with -AddToPath to make 'shard' and the LSP server available from any command prompt."
}
