# One-command Windows build & bundle driver for Motolii (MSVC x64 + MSYS2 + Flutter + PE/GStreamer audit).
[CmdletBinding()]
param(
    [ValidateSet("all", "deps", "lib", "test", "app", "bundle")]
    [string]$Target = "all",
    [string]$TestFilter = "",
    [switch]$ForceRelink,
    [switch]$SkipGstAudit
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ($env:OS -ne "Windows_NT") {
    throw "tools/win_build.ps1 must be run on Windows."
}

$RepoRoot = Split-Path -Parent $PSScriptRoot
$ToolsRoot = if ($env:MOTOLII_TOOLS_ROOT) { $env:MOTOLII_TOOLS_ROOT } else { "C:\motolii-tools" }

function Resolve-ExistingDir {
    param([string[]]$Candidates)
    foreach ($c in $Candidates) {
        if ($c -and (Test-Path -LiteralPath $c -PathType Container)) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }
    return $null
}

function ConvertTo-ShortPosixPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $resolved = (Resolve-Path -LiteralPath $Path).Path
    if ($resolved -match '\s') {
        try {
            $fso = New-Object -ComObject Scripting.FileSystemObject
            $short = $fso.GetFolder($resolved).ShortPath
            if ($short) { $resolved = $short }
        } catch {
            # Keep resolved path if 8.3 short names are disabled on the volume.
        }
    }
    return $resolved.Replace('\', '/')
}

function Test-MsvcX64Active {
    if (-not $env:VCToolsRedistDir) { return $false }
    if ($env:VSCMD_ARG_TGT_ARCH -and $env:VSCMD_ARG_TGT_ARCH -ne 'x64') { return $false }
    $cl = Get-Command "cl.exe" -CommandType Application -TotalCount 1 -ErrorAction SilentlyContinue
    if (-not $cl) { return $false }
    return ([string]$cl.Source -match '(?i)\\x64\\cl\.exe$')
}

function Import-MsvcX64Environment {
    if (Test-MsvcX64Active) {
        return
    }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path -LiteralPath $vswhere)) {
        throw "vswhere.exe not found at '$vswhere'. Install Visual Studio 2022+ with Desktop C++ x64 tools."
    }
    $installPath = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath |
        Where-Object { $_ -and $_.Trim() -ne '' } | Select-Object -First 1)
    if (-not $installPath) {
        throw "No Visual Studio installation with MSVC x64 C++ tools found."
    }
    $vcvars = Join-Path $installPath.Trim() "VC\Auxiliary\Build\vcvars64.bat"
    if (-not (Test-Path -LiteralPath $vcvars)) {
        throw "vcvars64.bat not found at '$vcvars'."
    }
    Write-Host "==> Importing MSVC x64 environment from $vcvars"
    # Invoke cmd.exe via ProcessStartInfo so quoting is identical across PowerShell 5.1 and 7+ argument-passing modes.
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = "cmd.exe"
    $psi.Arguments = "/d /s /c `"`"$vcvars`" >nul && set`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    if ($proc.ExitCode -ne 0) {
        throw "vcvars64.bat failed with exit code $($proc.ExitCode): $stderr"
    }
    foreach ($line in ($stdout -split "`r?`n")) {
        $idx = $line.IndexOf('=')
        if ($idx -gt 0) {
            $name = $line.Substring(0, $idx)
            $val = $line.Substring($idx + 1)
            Set-Item -Path "Env:$name" -Value $val
        }
    }
    if (-not (Test-MsvcX64Active)) {
        throw "Failed to initialize MSVC x64 environment (x64 cl.exe / VCToolsRedistDir missing)."
    }
}

function Set-OrderedPath {
    param(
        [string[]]$FrontDirs,
        [string[]]$MsysDirs
    )
    $existing = ($env:PATH -split ';') | Where-Object { $_ -and $_.Trim() -ne '' }
    $front = [System.Collections.Generic.List[string]]::new()
    $msys = [System.Collections.Generic.List[string]]::new()
    $tail = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    $normalize = {
        param([string]$Dir)
        if (-not $Dir) { return "" }
        return $Dir.Trim().Replace('/', '\').TrimEnd('\')
    }
    $addUnique = {
        param([System.Collections.Generic.List[string]]$Bucket, [string]$Dir)
        $norm = & $normalize $Dir
        if (-not $norm) { return }
        if ($seen.Add($norm)) {
            $Bucket.Add($norm)
        }
    }

    # Native toolchains first so MSVC link.exe / clang / python / ninja beat MSYS2 GNU tools.
    foreach ($d in $FrontDirs) {
        if ($d -and (Test-Path -LiteralPath $d -PathType Container)) {
            & $addUnique $front $d
        }
    }

    $msysSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($d in $MsysDirs) {
        if ($d -and (Test-Path -LiteralPath $d -PathType Container)) {
            [void]$msysSet.Add((& $normalize $d))
        }
    }

    foreach ($entry in $existing) {
        $norm = & $normalize $entry
        if (-not $norm) { continue }
        if ($msysSet.Contains($norm)) {
            continue
        }
        # Keep WindowsApps (WSL bash.exe / Store python stub), System32 (FIND.EXE), and Git's GNU usr\bin after MSYS2.
        if ($norm -match '(?i)\\Microsoft\\WindowsApps$' -or
            $norm -match '(?i)^[A-Z]:\\Windows(\\System32|\\SysWOW64)?$' -or
            $norm -match '(?i)\\Git\\usr\\bin$') {
            & $addUnique $tail $norm
        } else {
            & $addUnique $front $norm
        }
    }

    foreach ($d in $MsysDirs) {
        if ($d -and (Test-Path -LiteralPath $d -PathType Container)) {
            & $addUnique $msys $d
        }
    }

    $ordered = [System.Collections.Generic.List[string]]::new()
    foreach ($x in $front) { $ordered.Add($x) }
    foreach ($x in $msys) { $ordered.Add($x) }
    foreach ($x in $tail) { $ordered.Add($x) }
    $env:PATH = ($ordered -join ';')
}

function Invoke-Step {
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][scriptblock]$Action
    )
    Write-Host ""
    Write-Host "==> $Label"
    $global:LASTEXITCODE = 0
    & $Action
    if ($LASTEXITCODE -ne 0) {
        throw "Step '$Label' failed with exit code $LASTEXITCODE"
    }
}

function Clear-StaleEngineOutputs {
    param([switch]$Always)
    $sigPath = Join-Path $RepoRoot "engine\out\build.lib.sig"
    $targets = @(
        (Join-Path $RepoRoot "engine\out\libmotolii.dll"),
        (Join-Path $RepoRoot "engine\out\dawn.node")
    )
    $inputs = @(
        (Join-Path $RepoRoot "engine\out\deps.stamp"),
        (Join-Path $RepoRoot "engine\third_party\filament_src\out\wgpu_install\lib\x86_64\webgpu_dawn.lib"),
        (Join-Path $RepoRoot "engine\third_party\filament_src\out\wgpu\third_party\dawn\src\dawn\native\webgpu_dawn.lib")
    )

    $removedAny = $false
    foreach ($outPath in $targets) {
        if (-not (Test-Path -LiteralPath $outPath)) { continue }
        $shouldClean = [bool]$Always
        $reason = "ForceRelink"
        if (-not $shouldClean) {
            $outTime = (Get-Item -LiteralPath $outPath).LastWriteTimeUtc
            foreach ($inp in $inputs) {
                if ((Test-Path -LiteralPath $inp) -and ((Get-Item -LiteralPath $inp).LastWriteTimeUtc -gt $outTime)) {
                    $shouldClean = $true
                    $reason = "$inp is newer than $(Split-Path -Leaf $outPath)"
                    break
                }
            }
        }
        if ($shouldClean) {
            Write-Host "==> Clearing $outPath ($reason)"
            try {
                Remove-Item -LiteralPath $outPath -Force
            } catch {
                throw "Failed to remove '$outPath' (is motolii.exe or a worker still running?): $_"
            }
            if (Test-Path -LiteralPath $outPath) {
                throw "'$outPath' still exists after removal (is motolii.exe or a worker still running?)."
            }
            $removedAny = $true
        }
    }
    if ($removedAny -and (Test-Path -LiteralPath $sigPath)) {
        Remove-Item -LiteralPath $sigPath -Force
    }
}

Import-MsvcX64Environment

$NeedEngine = $Target -in @("all", "deps", "lib", "test")
$NeedBundle = $Target -in @("all", "bundle")

$MsysRoot = Resolve-ExistingDir @($env:MOTOLII_MSYS2, "C:\msys64")
$MsysZsh = if ($MsysRoot) { Join-Path $MsysRoot "usr\bin\zsh.exe" } else { $null }
if ($NeedEngine -and (-not $MsysZsh -or -not (Test-Path -LiteralPath $MsysZsh))) {
    throw "MSYS2 zsh.exe not found (checked MOTOLII_MSYS2 and C:\msys64\usr\bin\zsh.exe)."
}

$LlvmBin = Resolve-ExistingDir @($env:MOTOLII_LLVM, (Join-Path $ToolsRoot "llvm\bin"), (Join-Path $env:ProgramFiles "LLVM\bin"))
if ($NeedEngine -and (-not $LlvmBin -or -not (Test-Path -LiteralPath (Join-Path $LlvmBin "clang.exe")))) {
    throw "LLVM clang.exe not found (checked MOTOLII_LLVM, $ToolsRoot\llvm\bin, Program Files\LLVM\bin)."
}

$GoBin = Resolve-ExistingDir @($env:MOTOLII_GO, (Join-Path $ToolsRoot "go\bin"), (Join-Path $env:ProgramFiles "Go\bin"))
$CorrosionDir = Resolve-ExistingDir @($env:MOTOLII_CORROSION, (Join-Path $ToolsRoot "corrosion"))
$VcpkgDir = Resolve-ExistingDir @($env:MOTOLII_LIBRARIES, "C:\vcpkg\installed\x64-windows")
$GstDir = Resolve-ExistingDir @(
    $env:GSTREAMER_1_0_ROOT_MSVC_X86_64,
    (Join-Path $env:ProgramFiles "gstreamer\1.0\msvc_x86_64"),
    "C:\gstreamer\1.0\msvc_x86_64",
    (Join-Path $ToolsRoot "gstreamer\1.0\msvc_x86_64")
)

if ($NeedEngine -and -not $VcpkgDir) {
    throw "vcpkg x64-windows not found (checked MOTOLII_LIBRARIES and C:\vcpkg\installed\x64-windows)."
}
if (($NeedEngine -or $NeedBundle) -and -not $GstDir) {
    throw "GStreamer MSVC x86_64 not found (checked GSTREAMER_1_0_ROOT_MSVC_X86_64 and standard paths)."
}

if ($VcpkgDir) {
    $env:MOTOLII_LIBRARIES = $VcpkgDir.Replace('\', '/')
}
if ($CorrosionDir) {
    $env:MOTOLII_CORROSION = $CorrosionDir.Replace('\', '/')
}
if ($GstDir) {
    $GstPosix = ConvertTo-ShortPosixPath $GstDir
    $env:GSTREAMER_1_0_ROOT_MSVC_X86_64 = $GstPosix
    $PkgConfigExe = Join-Path $GstDir "bin\pkg-config.exe"
    if (Test-Path -LiteralPath $PkgConfigExe) {
        $env:PKG_CONFIG = "$GstPosix/bin/pkg-config.exe"
    }
}

$PythonDirs = @()
$pyProbe = "import os, sys; print(os.path.dirname(os.path.realpath(sys.executable)))"
$pyDir = $null
foreach ($candName in @("python", "python3")) {
    foreach ($cmd in @(Get-Command $candName -CommandType Application -ErrorAction SilentlyContinue)) {
        $src = [string]$cmd.Source
        if (-not $src -or $src -match '(?i)\\Microsoft\\WindowsApps\\') { continue }
        # Skip extensionless POSIX shims (e.g. pyenv-win/shims/python) that PowerShell cannot invoke directly.
        if (-not [System.IO.Path]::GetExtension($src)) { continue }
        $out = (& $src -c $pyProbe 2>$null)
        if ($LASTEXITCODE -eq 0 -and $out) {
            $candDir = ($out | Where-Object { $_ -and $_.Trim() -ne '' } | Select-Object -Last 1)
            if ($candDir -and (Test-Path -LiteralPath $candDir.Trim() -PathType Container)) {
                $pyDir = $candDir.Trim()
                break
            }
        }
    }
    if ($pyDir) { break }
}
if (-not $pyDir) {
    $pyLauncher = Get-Command "py.exe" -CommandType Application -TotalCount 1 -ErrorAction SilentlyContinue
    if ($pyLauncher) {
        $out = (& ([string]$pyLauncher.Source) -3 -c $pyProbe 2>$null)
        if ($LASTEXITCODE -eq 0 -and $out) {
            $candDir = ($out | Where-Object { $_ -and $_.Trim() -ne '' } | Select-Object -Last 1)
            if ($candDir -and (Test-Path -LiteralPath $candDir.Trim() -PathType Container)) {
                $pyDir = $candDir.Trim()
            }
        }
    }
}
if ($pyDir) {
    $PythonDirs = @($pyDir, (Join-Path $pyDir "Scripts"))
}

$frontDirs = @()
if ($LlvmBin) { $frontDirs += $LlvmBin }
if ($GoBin) { $frontDirs += $GoBin }
if ($GstDir) { $frontDirs += (Join-Path $GstDir "bin") }
$frontDirs += $PythonDirs

$msysDirs = @()
if ($MsysRoot) {
    $msysDirs += (Join-Path $MsysRoot "usr\bin")
    $msysDirs += (Join-Path $MsysRoot "usr\bin\core_perl")
}
Set-OrderedPath -FrontDirs $frontDirs -MsysDirs $msysDirs

$env:MSYS2_PATH_TYPE = "inherit"
$env:SHELLOPTS = "igncr"
Remove-Item Env:MSYSTEM -ErrorAction SilentlyContinue

Write-Host "==> Motolii Windows Build ($Target)"
Write-Host "    Repo      : $RepoRoot"
if ($LlvmBin) { Write-Host "    LLVM      : $LlvmBin" }
if ($env:GSTREAMER_1_0_ROOT_MSVC_X86_64) { Write-Host "    GStreamer : $env:GSTREAMER_1_0_ROOT_MSVC_X86_64" }
if ($env:MOTOLII_LIBRARIES) { Write-Host "    vcpkg     : $env:MOTOLII_LIBRARIES" }
if ($MsysRoot) { Write-Host "    MSYS2     : $MsysRoot" }

$PwshExe = (Get-Process -Id $PID).Path
if (-not $PwshExe) { $PwshExe = "pwsh" }

Push-Location $RepoRoot
try {
    switch ($Target) {
        "deps" {
            Remove-Item -LiteralPath (Join-Path $RepoRoot "engine\out\deps.stamp") -Force -ErrorAction SilentlyContinue
            Clear-StaleEngineOutputs -Always
            Invoke-Step "Engine dependencies & libmotolii.dll (engine/build.sh lib)" {
                & $MsysZsh "engine/build.sh" "lib"
            }
        }
        "lib" {
            Clear-StaleEngineOutputs -Always:$ForceRelink
            Invoke-Step "Engine library (engine/build.sh lib)" {
                & $MsysZsh "engine/build.sh" "lib"
            }
        }
        "test" {
            Clear-StaleEngineOutputs -Always:$ForceRelink
            $testLabel = if ($TestFilter) { "Engine C++ tests (engine/build.sh test $TestFilter)" } else { "Engine C++ tests (engine/build.sh test)" }
            Invoke-Step $testLabel {
                if ($TestFilter) {
                    & $MsysZsh "engine/build.sh" "test" $TestFilter
                } else {
                    & $MsysZsh "engine/build.sh" "test"
                }
            }
        }
        "app" {
            Invoke-Step "Flutter Windows release (flutter build windows --release)" {
                Push-Location (Join-Path $RepoRoot "app")
                try {
                    & flutter build windows --release
                } finally {
                    Pop-Location
                }
            }
        }
        "bundle" {
            Invoke-Step "Windows self-contained bundle & audits (packaging/windows/bundle_windows.ps1)" {
                $prevSkip = $env:MOTOLII_SKIP_GST_AUDIT
                if ($SkipGstAudit) { $env:MOTOLII_SKIP_GST_AUDIT = "1" }
                try {
                    & $PwshExe -NoProfile -File (Join-Path $RepoRoot "packaging\windows\bundle_windows.ps1")
                } finally {
                    if ($null -eq $prevSkip) {
                        Remove-Item Env:MOTOLII_SKIP_GST_AUDIT -ErrorAction SilentlyContinue
                    } else {
                        $env:MOTOLII_SKIP_GST_AUDIT = $prevSkip
                    }
                }
            }
        }
        "all" {
            Clear-StaleEngineOutputs -Always:$ForceRelink
            Invoke-Step "Engine library (engine/build.sh lib)" {
                & $MsysZsh "engine/build.sh" "lib"
            }
            Invoke-Step "Flutter Windows release (flutter build windows --release)" {
                Push-Location (Join-Path $RepoRoot "app")
                try {
                    & flutter build windows --release
                } finally {
                    Pop-Location
                }
            }
            Invoke-Step "Windows self-contained bundle & audits (packaging/windows/bundle_windows.ps1)" {
                $prevSkip = $env:MOTOLII_SKIP_GST_AUDIT
                if ($SkipGstAudit) { $env:MOTOLII_SKIP_GST_AUDIT = "1" }
                try {
                    & $PwshExe -NoProfile -File (Join-Path $RepoRoot "packaging\windows\bundle_windows.ps1")
                } finally {
                    if ($null -eq $prevSkip) {
                        Remove-Item Env:MOTOLII_SKIP_GST_AUDIT -ErrorAction SilentlyContinue
                    } else {
                        $env:MOTOLII_SKIP_GST_AUDIT = $prevSkip
                    }
                }
            }
        }
    }
} finally {
    Pop-Location
}

Write-Host ""
Write-Host "OK: Motolii Windows build ($Target) completed."
