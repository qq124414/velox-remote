#Requires -Version 5.1
<#
.SYNOPSIS
    Builds and optionally packages Velox Remote for Windows (Rust vx-ffi + vx-relay,
    VeloxMediaCore, Session 0 VeloxRemoteSvc, WinUI 3 VeloxRemoteUI, Portable ZIP, and Inno Setup EXE).
.DESCRIPTION
    1. Compiles shared headless Rust core (`vx_ffi.dll`, `vx_ffi.dll.lib`) and standalone
       signaling/relay server (`vx-relay.exe`) via Cargo.
    2. Configures & builds `VeloxMediaCore` and Session 0 `VeloxRemoteSvc` via CMake + vcpkg.
    3. Builds WinUI 3 `VeloxRemoteUI.vcxproj` via MSBuild (unpackaged Windows App SDK 1.6+).
    4. Stages all runtime binaries & WinUI 3 payloads cleanly into `platforms\windows\build\stage\`.
    5. When `-Package` is passed, produces:
       - `dist\VeloxRemote-<Version>-win64-portable.zip` (or `win-arm64`)
       - `dist\VeloxRemote-Setup-<Version>-<arch>.exe` via Inno Setup 6 (`ISCC.exe`)
       - `dist\SHA256SUMS-windows.txt`
.PARAMETER Configuration
    Build configuration: Release (default) or Debug.
.PARAMETER Arch
    Target architecture: x64 (default) or ARM64.
.PARAMETER Version
    Semantic release version used in installer/archive filenames (default: 0.1.0).
.PARAMETER VcpkgRoot
    Path to vcpkg checkout (defaults to $env:VCPKG_ROOT, $env:VCPKG_INSTALLATION_ROOT, or C:\vcpkg).
.PARAMETER Package
    Build and package portable ZIP, Inno Setup 6 installer EXE (when ISCC.exe is found), and SHA-256 checksums into `dist\`.
.PARAMETER RequireInstaller
    Fail the build if `-Package` is specified and Inno Setup (`ISCC.exe`) is not installed.
.PARAMETER SkipUi
    Skip MSBuild compilation of VeloxRemoteUI.vcxproj (cannot be combined with `-Package`).
.PARAMETER InstallService
    Install and start Session 0 VeloxRemoteSvc after building (requires elevated PowerShell).
#>
[CmdletBinding()]
param(
    [ValidateSet("Release", "Debug")]
    [string]$Configuration = "Release",

    [ValidateSet("x64", "ARM64")]
    [string]$Arch = "x64",

    [string]$Version = "0.1.0",

    [string]$VcpkgRoot = "",

    [switch]$Package,

    [switch]$RequireInstaller,

    [switch]$SkipUi,

    [switch]$InstallService
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Resolve-VcpkgRoot {
    param([string]$ExplicitRoot)
    $candidates = @(
        $ExplicitRoot,
        $env:VCPKG_ROOT,
        $env:VCPKG_INSTALLATION_ROOT,
        "C:\vcpkg"
    )
    foreach ($dir in $candidates) {
        if ($dir -and (Test-Path (Join-Path $dir "scripts\buildsystems\vcpkg.cmake"))) {
            return (Resolve-Path $dir).Path
        }
    }
    return ""
}

function Resolve-MSBuildPath {
    $cmd = Get-Command msbuild.exe -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $vsPath = (& $vswhere -latest -requires Microsoft.Component.MSBuild -property installationPath | Select-Object -First 1)
        if ($vsPath) {
            $candidate = Join-Path $vsPath.Trim() "MSBuild\Current\Bin\MSBuild.exe"
            if (Test-Path $candidate) {
                return $candidate
            }
        }
    }
    return ""
}

function Resolve-IsccPath {
    foreach ($name in @("ISCC.exe", "iscc.exe")) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd) {
            return $cmd.Source
        }
    }
    $candidates = @(
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "${env:ProgramFiles}\Inno Setup 6\ISCC.exe",
        "${env:LOCALAPPDATA}\Programs\Inno Setup 6\ISCC.exe",
        "C:\ProgramData\chocolatey\bin\ISCC.exe"
    )
    foreach ($path in $candidates) {
        if ($path -and (Test-Path $path)) {
            return $path
        }
    }
    return ""
}

function Copy-StagePayload {
    param(
        [string]$SourceDir,
        [string]$DestinationDir
    )
    $resolvedSource = (Resolve-Path $SourceDir).Path.TrimEnd('\', '/')
    $excludedExtensions = @(".pdb", ".lib", ".exp", ".ilk", ".iobj", ".ipdb", ".recipe", ".lastbuildstate", ".tlog")
    $items = @(Get-ChildItem -Path $resolvedSource -Recurse -Force)
    foreach ($item in $items) {
        $relPath = $item.FullName.Substring($resolvedSource.Length).TrimStart('\', '/')
        $destPath = Join-Path $DestinationDir $relPath
        if ($item.PSIsContainer) {
            if (-not (Test-Path $destPath)) {
                New-Item -ItemType Directory -Force -Path $destPath | Out-Null
            }
            continue
        }
        if ($excludedExtensions -contains $item.Extension.ToLowerInvariant()) {
            continue
        }
        $parentDir = Split-Path -Parent $destPath
        if (-not (Test-Path $parentDir)) {
            New-Item -ItemType Directory -Force -Path $parentDir | Out-Null
        }
        Copy-Item -Path $item.FullName -Destination $destPath -Force
    }
}

function Write-Sha256SumsFile {
    param(
        [string[]]$FilePaths,
        [string]$OutputFile
    )
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($filePath in $FilePaths) {
        if (Test-Path $filePath) {
            $hash = (Get-FileHash -Path $filePath -Algorithm SHA256).Hash.ToLowerInvariant()
            $fileName = Split-Path -Leaf $filePath
            $lines.Add("$hash  $fileName")
        }
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllLines($OutputFile, $lines.ToArray(), $utf8NoBom)
}

if ($Package -and $SkipUi) {
    throw "-Package requires VeloxRemoteUI.exe and cannot be combined with -SkipUi."
}

$ScriptDir    = Split-Path -Parent $MyInvocation.MyCommand.Path
$WinDir       = (Resolve-Path (Split-Path -Parent $ScriptDir)).Path
$RepoRoot     = (Resolve-Path (Join-Path $WinDir "..\..")).Path
$BuildDir     = Join-Path $WinDir "build\$Arch"
$StageDir     = Join-Path $WinDir "build\stage"
$DistRoot     = Join-Path $RepoRoot "dist"
$DevDistDir   = Join-Path $DistRoot "windows\$Arch\$Configuration"
$InstallerIss = Join-Path $WinDir "installer\VeloxRemote.iss"
$ManifestPath = Join-Path $WinDir "app.manifest"

$ArchLower       = $Arch.ToLowerInvariant()
$PortableTag     = if ($Arch -eq "ARM64") { "win-arm64" } else { "win64" }
$RustTarget      = if ($Arch -eq "ARM64") { "aarch64-pc-windows-msvc" } else { "x86_64-pc-windows-msvc" }
$VcpkgTriplet    = if ($Arch -eq "ARM64") { "arm64-windows" } else { "x64-windows" }
$CargoProfileDir = if ($Configuration -eq "Release") { "release" } else { "debug" }
$ResolvedVcpkg   = Resolve-VcpkgRoot -ExplicitRoot $VcpkgRoot

$TotalSteps = if ($Package) { 5 } else { 4 }

# ---------------------------------------------------------------------------
# Step 1: Rust vx-ffi & vx-relay
# ---------------------------------------------------------------------------
Write-Host "==> [1/$TotalSteps] Building Rust vx-ffi & vx-relay ($RustTarget, $Configuration)..." -ForegroundColor Cyan
Push-Location $RepoRoot
try {
    $cargoArgs = @("build", "-p", "vx-ffi", "-p", "vx-relay", "--target", $RustTarget)
    if ($Configuration -eq "Release") {
        $cargoArgs += "--release"
    }
    & cargo @cargoArgs
    if ($LASTEXITCODE -ne 0) {
        throw "Cargo build failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}

$RustOutDir = Join-Path $RepoRoot "target\$RustTarget\$CargoProfileDir"
$VxFfiDll   = Join-Path $RustOutDir "vx_ffi.dll"
$VxFfiLib   = Join-Path $RustOutDir "vx_ffi.dll.lib"
$VxRelayExe = Join-Path $RustOutDir "vx-relay.exe"

foreach ($requiredRustArtifact in @($VxFfiDll, $VxFfiLib, $VxRelayExe)) {
    if (-not (Test-Path $requiredRustArtifact)) {
        throw "Expected Rust build artifact not found: $requiredRustArtifact"
    }
}

# ---------------------------------------------------------------------------
# Step 2: CMake VeloxMediaCore & Session 0 VeloxRemoteSvc
# ---------------------------------------------------------------------------
Write-Host "==> [2/$TotalSteps] Configuring & building VeloxMediaCore + VeloxRemoteSvc (CMake)..." -ForegroundColor Cyan
$cmakeArgs = @(
    "-S", $WinDir,
    "-B", $BuildDir,
    "-A", $Arch,
    "-DVX_FFI_LIBRARY=$VxFfiLib"
)
if ($ResolvedVcpkg) {
    $cmakeArgs += "-DCMAKE_TOOLCHAIN_FILE=$(Join-Path $ResolvedVcpkg 'scripts\buildsystems\vcpkg.cmake')"
    $cmakeArgs += "-DVCPKG_TARGET_TRIPLET=$VcpkgTriplet"
} else {
    Write-Warning "vcpkg root not found; ensure wil, cppwinrt, vigemclient, and nlohmann-json are discoverable by CMake."
}

& cmake @cmakeArgs
if ($LASTEXITCODE -ne 0) {
    throw "CMake configure failed with exit code $LASTEXITCODE"
}

& cmake --build $BuildDir --config $Configuration --parallel
if ($LASTEXITCODE -ne 0) {
    throw "CMake build failed with exit code $LASTEXITCODE"
}

$CmakeBinDir = Join-Path $BuildDir $Configuration
$SvcExe      = Join-Path $CmakeBinDir "VeloxRemoteSvc.exe"
if (-not (Test-Path $SvcExe)) {
    throw "Expected Session 0 service binary not found: $SvcExe"
}

# ---------------------------------------------------------------------------
# Step 3: MSBuild WinUI 3 VeloxRemoteUI.vcxproj
# ---------------------------------------------------------------------------
$UiProject = Join-Path $WinDir "VeloxRemoteUI.vcxproj"
$UiBinDir  = Join-Path $WinDir "bin\$Arch\$Configuration"
$UiExe     = Join-Path $UiBinDir "VeloxRemoteUI.exe"

if (-not $SkipUi -and (Test-Path $UiProject)) {
    Write-Host "==> [3/$TotalSteps] Restoring & building WinUI 3 client (VeloxRemoteUI.vcxproj via MSBuild)..." -ForegroundColor Cyan
    $msbuildPath = Resolve-MSBuildPath
    if (-not $msbuildPath) {
        throw "MSBuild.exe not found. Run from Visual Studio 2022 Developer PowerShell or pass -SkipUi."
    }

    & $msbuildPath $UiProject `
        "/restore" `
        "/p:Configuration=$Configuration" `
        "/p:Platform=$Arch" `
        "/p:VeloxMediaBuildDir=$BuildDir" `
        "/p:VeloxMediaCoreLibDir=$CmakeBinDir" `
        "/p:VeloxRustLibDir=$RustOutDir" `
        "/m"
    if ($LASTEXITCODE -ne 0) {
        throw "MSBuild VeloxRemoteUI failed with exit code $LASTEXITCODE"
    }
} else {
    Write-Host "==> [3/$TotalSteps] Skipping VeloxRemoteUI.vcxproj build." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# Step 4: Clean staging into platforms\windows\build\stage\
# ---------------------------------------------------------------------------
Write-Host "==> [4/$TotalSteps] Staging runtime payloads into $StageDir..." -ForegroundColor Cyan
if (Test-Path $StageDir) {
    Remove-Item -Path $StageDir -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null

# Stage WinUI 3 executable, XBF, PRI, and Windows App SDK runtime payloads first
if (Test-Path $UiBinDir) {
    Copy-StagePayload -SourceDir $UiBinDir -DestinationDir $StageDir
}

# Stage vcpkg runtime DLLs (e.g., ViGEmClient.dll) if installed in build tree
$VcpkgBinDir = Join-Path $BuildDir "vcpkg_installed\$VcpkgTriplet\bin"
if (Test-Path $VcpkgBinDir) {
    Get-ChildItem -Path $VcpkgBinDir -Filter "*.dll" -File | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination $StageDir -Force
    }
}

# Stage CMake service binary and optional ViGEmClient.dll
Copy-Item -Path $SvcExe -Destination $StageDir -Force
$CmakeVigemDll = Join-Path $CmakeBinDir "ViGEmClient.dll"
if (Test-Path $CmakeVigemDll) {
    Copy-Item -Path $CmakeVigemDll -Destination $StageDir -Force
}

# Stage Rust core DLL and standalone relay executable
Copy-Item -Path $VxFfiDll -Destination $StageDir -Force
Copy-Item -Path $VxRelayExe -Destination $StageDir -Force

# Stage application manifest metadata for installer reference
if (Test-Path $ManifestPath) {
    Copy-Item -Path $ManifestPath -Destination $StageDir -Force
}

# Validate required staged core binaries, self-contained Windows App SDK runtime DLLs, and manifest
$RequiredStaged = @("VeloxRemoteSvc.exe", "vx_ffi.dll", "vx-relay.exe", "app.manifest")
if (-not $SkipUi) {
    $RequiredStaged = @(
        "VeloxRemoteUI.exe",
        "Microsoft.WindowsAppRuntime.dll",
        "Microsoft.ui.xaml.dll"
    ) + $RequiredStaged
}
foreach ($binName in $RequiredStaged) {
    $stagedPath = Join-Path $StageDir $binName
    if (-not (Test-Path $stagedPath)) {
        throw "Required staged binary missing from $StageDir : $binName"
    }
}

# Mirror into dev output folder for local execution
New-Item -ItemType Directory -Force -Path $DevDistDir | Out-Null
Copy-StagePayload -SourceDir $StageDir -DestinationDir $DevDistDir

# ---------------------------------------------------------------------------
# Step 5: Packaging (Portable ZIP + Inno Setup 6 EXE + SHA-256 checksums)
# ---------------------------------------------------------------------------
if ($Package) {
    Write-Host "==> [5/$TotalSteps] Packaging Windows installers into $DistRoot..." -ForegroundColor Cyan
    New-Item -ItemType Directory -Force -Path $DistRoot | Out-Null

    $PackagedFiles = New-Object System.Collections.Generic.List[string]

    # 5a. Portable ZIP archive
    $PortableZipPath = Join-Path $DistRoot "VeloxRemote-$Version-$PortableTag-portable.zip"
    if (Test-Path $PortableZipPath) {
        Remove-Item -Path $PortableZipPath -Force
    }
    Compress-Archive -Path (Join-Path $StageDir "*") -DestinationPath $PortableZipPath -CompressionLevel Optimal -Force
    if (-not (Test-Path $PortableZipPath)) {
        throw "Failed to create portable archive: $PortableZipPath"
    }
    $PackagedFiles.Add($PortableZipPath)
    Write-Host "    Created portable ZIP: $PortableZipPath" -ForegroundColor Green

    # 5b. Inno Setup 6 Installer EXE
    $ExpectedSetupExe = Join-Path $DistRoot "VeloxRemote-Setup-$Version-$ArchLower.exe"
    $isccPath = Resolve-IsccPath
    if ($isccPath) {
        if (-not (Test-Path $InstallerIss)) {
            throw "Inno Setup script not found at $InstallerIss"
        }
        Write-Host "    Compiling Inno Setup installer via $isccPath..." -ForegroundColor Cyan
        & $isccPath `
            "/DAppVersion=$Version" `
            "/DAppArch=$ArchLower" `
            "/DStageDir=$StageDir" `
            "/DOutputDir=$DistRoot" `
            $InstallerIss
        if ($LASTEXITCODE -ne 0) {
            throw "Inno Setup compilation failed with exit code $LASTEXITCODE"
        }
        if (-not (Test-Path $ExpectedSetupExe)) {
            throw "Inno Setup succeeded but expected installer was not found at $ExpectedSetupExe"
        }
        $PackagedFiles.Add($ExpectedSetupExe)
        Write-Host "    Created installer EXE: $ExpectedSetupExe" -ForegroundColor Green
    } elseif ($RequireInstaller) {
        throw "Inno Setup 6 (ISCC.exe) not found and -RequireInstaller was specified. Install via 'choco install innosetup' or 'winget install JRSoftware.InnoSetup'."
    } else {
        Write-Warning "Inno Setup 6 (ISCC.exe) not found on PATH or standard Program Files paths; skipped Setup EXE. Install via 'choco install innosetup' or 'winget install JRSoftware.InnoSetup'."
    }

    # 5c. SHA-256 Checksums
    $ChecksumsFile = Join-Path $DistRoot "SHA256SUMS-windows.txt"
    Write-Sha256SumsFile -FilePaths $PackagedFiles.ToArray() -OutputFile $ChecksumsFile
    Write-Host "    Wrote SHA-256 checksums: $ChecksumsFile" -ForegroundColor Green
}

Write-Host "Build complete. Staged payload: $StageDir" -ForegroundColor Green

if ($InstallService) {
    $StagedSvcExe = Join-Path $StageDir "VeloxRemoteSvc.exe"
    Write-Host "==> Installing & starting Session 0 VeloxRemoteSvc..." -ForegroundColor Cyan
    & $StagedSvcExe --install
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to install VeloxRemoteSvc (ensure PowerShell is running as Administrator)."
    }
    Write-Host "VeloxRemoteSvc installed and running." -ForegroundColor Green
}
