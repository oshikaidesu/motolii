# Packages a self-contained Windows Release directory for Motolii (ready for Velopack `vpk pack`).
# Usage: pwsh packaging/windows/bundle_windows.ps1 [-SrcDir app/build/windows/x64/runner/Release] [-DstDir app/build/release/windows]
param(
  [string]$SrcDir = "",
  [string]$DstDir = ""
)

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path "$PSScriptRoot/../..").Path
$ManifestPath = Join-Path $RepoRoot "packaging/bundle_manifest.json"
if (-not (Test-Path $ManifestPath)) {
  throw "Bundle manifest not found: $ManifestPath"
}
$Manifest = Get-Content -Path $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$Plugins = @((@($Manifest.gstreamer_plugins.common) + @($Manifest.gstreamer_plugins.windows)) | ForEach-Object { "gst$_.dll" })
$AuxBins = @($Manifest.workers_and_addons.windows)
$IblRooms = @($Manifest.ibl_rooms)
$RuntimeFiles = @($Manifest.runtime_files)
$RuntimeDirs = @($Manifest.runtime_dirs)

if (-not $SrcDir) { $SrcDir = Join-Path $RepoRoot "app/build/windows/x64/runner/Release" }
if (-not $DstDir) { $DstDir = Join-Path $RepoRoot "app/build/release/windows" }

if (-not (Test-Path $SrcDir)) {
  throw "Flutter Windows Release directory not found: $SrcDir"
}

$EngineOut = Join-Path $RepoRoot "engine/out"
$EngineDll = Join-Path $EngineOut "libmotolii.dll"
if (-not (Test-Path $EngineDll)) {
  throw "Engine library not found: $EngineDll (run engine/build.sh lib first)"
}

Write-Host "==> Creating self-contained Windows release directory: $DstDir"
if (Test-Path $DstDir) { Remove-Item -Recurse -Force $DstDir }
New-Item -ItemType Directory -Path $DstDir -Force | Out-Null
Copy-Item -Recurse -Force (Join-Path $SrcDir "*") $DstDir

# 1. Copy GStreamer runtime DLLs first so engine/out/*.dll always take precedence on name collisions
$DstEngineOut = Join-Path $DstDir "engine/out"
New-Item -ItemType Directory -Path $DstEngineOut -Force | Out-Null
if ($env:GSTREAMER_1_0_ROOT_MSVC_X86_64) {
  $GstBin = Join-Path $env:GSTREAMER_1_0_ROOT_MSVC_X86_64 "bin"
  if (Test-Path $GstBin) {
    Get-ChildItem -Path $GstBin -Filter "*.dll" | ForEach-Object {
      Copy-Item -Force $_.FullName $DstDir
    }
  }
  $GstPluginSrc = Join-Path $env:GSTREAMER_1_0_ROOT_MSVC_X86_64 "lib/gstreamer-1.0"
  if (Test-Path $GstPluginSrc) {
    $GstPluginDst = Join-Path $DstDir "gstreamer-1.0"
    New-Item -ItemType Directory -Path $GstPluginDst -Force | Out-Null
    foreach ($plugin in $Plugins) {
      $src = Join-Path $GstPluginSrc $plugin
      if (Test-Path $src) {
        Copy-Item -Force $src $GstPluginDst
      }
    }
  }
}

# Copy libmotolii.dll + engine runtime DLLs + ANGLE DLLs beside motolii.exe
Get-ChildItem -Path $EngineOut -Filter "*.dll" | ForEach-Object {
  Copy-Item -Force $_.FullName $DstDir
}
$AngleDir = Join-Path $RepoRoot "engine/third_party/angle"
if (Test-Path $AngleDir) {
  Get-ChildItem -Path $AngleDir -Filter "*.dll" | ForEach-Object {
    Copy-Item -Force $_.FullName $DstDir
    # angle.node is loaded by external node.exe with LOAD_WITH_ALTERED_SEARCH_PATH from engine/out.
    Copy-Item -Force $_.FullName $DstEngineOut
  }
}

foreach ($auxBin in $AuxBins) {
  $auxSrc = Join-Path $EngineOut $auxBin
  if (Test-Path $auxSrc) {
    Copy-Item -Force $auxSrc $DstEngineOut
  }
}

# Copy MSVC runtime DLLs from a single CRT directory so minor versions never mix
$VcRedistDir = $null
if ($env:VCToolsRedistDir) {
  $VcRedistDir = Get-ChildItem -Path (Join-Path $env:VCToolsRedistDir "x64") -Directory -Filter "Microsoft.VC14*.CRT" -ErrorAction SilentlyContinue |
    Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $VcRedistDir) {
  Write-Warning "VCToolsRedistDir CRT directory not found; falling back to C:\Windows\System32"
  $VcRedistDir = "C:\Windows\System32"
}
foreach ($dllName in @(
  "vcruntime140.dll", "vcruntime140_1.dll",
  "msvcp140.dll", "msvcp140_1.dll", "msvcp140_2.dll",
  "msvcp140_atomic_wait.dll", "msvcp140_codecvt_ids.dll",
  "concrt140.dll"
)) {
  $cand = Join-Path $VcRedistDir $dllName
  if (Test-Path $cand) {
    Copy-Item -Force $cand $DstDir
    # dawn.node / angle.node are loaded by external node.exe with LOAD_WITH_ALTERED_SEARCH_PATH from engine/out.
    Copy-Item -Force $cand $DstEngineOut
  }
}

# 2. Bundle Filament materials, IBL/skybox rooms, LGPL ffmpeg, runtime JS/data assets, and shelves/
$DstWebGpu = Join-Path $DstEngineOut "filament_webgpu"
New-Item -ItemType Directory -Path $DstWebGpu -Force | Out-Null
Get-ChildItem -Path (Join-Path $EngineOut "filament_webgpu") -Filter "*.filamat" | ForEach-Object {
  Copy-Item -Force $_.FullName $DstWebGpu
}
foreach ($room in $IblRooms) {
  $roomSrc = Join-Path $EngineOut $room
  if (Test-Path $roomSrc) {
    Copy-Item -Recurse -Force $roomSrc (Join-Path $DstEngineOut $room)
  }
}

# Copy Windows SDK DXC (dxil.dll + dxcompiler.dll) so Dawn D3D12 compiles SM 6.x shaders instead of falling back to FXC.
$DxcDir = $null
if ((Test-Path (Join-Path $EngineOut "dxcompiler.dll")) -and (Test-Path (Join-Path $EngineOut "dxil.dll"))) {
  $DxcDir = $EngineOut
} else {
  $SdkRoots = @()
  if ($env:WindowsSdkDir) { $SdkRoots += $env:WindowsSdkDir.TrimEnd('\', '/') }
  $SdkRoots += "C:\Program Files (x86)\Windows Kits\10"
  foreach ($sdkRoot in $SdkRoots) {
    $binGlob = Join-Path $sdkRoot "bin\*\x64"
    $DxcDir = Get-ChildItem -Path $binGlob -Directory -ErrorAction SilentlyContinue |
      Where-Object { (Test-Path (Join-Path $_.FullName "dxcompiler.dll")) -and (Test-Path (Join-Path $_.FullName "dxil.dll")) } |
      Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
    if ($DxcDir) { break }
  }
}
if (-not $DxcDir) {
  throw "Windows SDK dxil.dll / dxcompiler.dll not found (required by Dawn D3D12 DXC)"
}
foreach ($dxcDll in @("dxil.dll", "dxcompiler.dll")) {
  $src = Join-Path $DxcDir $dxcDll
  Copy-Item -Force $src $DstDir
  Copy-Item -Force $src $DstEngineOut
}

foreach ($ffBin in @("ffmpeg.exe", "ffprobe.exe")) {
  $ffSrc = Join-Path $RepoRoot "engine/third_party/ffmpeg_lgpl/bin/$ffBin"
  if (Test-Path $ffSrc) {
    $ffDst = Join-Path $DstDir "engine/third_party/ffmpeg_lgpl/bin"
    New-Item -ItemType Directory -Path $ffDst -Force | Out-Null
    Copy-Item -Force $ffSrc $ffDst
  }
}
# Keep ffmpeg.exe / ffprobe.exe self-contained beside their own LGPL DLLs and VC++ CRT.
$FfDstDir = Join-Path $DstDir "engine/third_party/ffmpeg_lgpl/bin"
if (Test-Path $FfDstDir) {
  $FfSrcBin = Join-Path $RepoRoot "engine/third_party/ffmpeg_lgpl/bin"
  if (Test-Path $FfSrcBin) {
    Get-ChildItem -Path $FfSrcBin -Filter "*.dll" -File | ForEach-Object {
      Copy-Item -Force $_.FullName $FfDstDir
    }
  }
  foreach ($pat in @("av*.dll", "sw*.dll")) {
    Get-ChildItem -Path $EngineOut -Filter $pat -File -ErrorAction SilentlyContinue | ForEach-Object {
      $dstFf = Join-Path $FfDstDir $_.Name
      if (-not (Test-Path $dstFf)) { Copy-Item -Force $_.FullName $dstFf }
    }
  }
  foreach ($extraFfDll in @("z-1.dll")) {
    $srcFf = Join-Path $DstDir $extraFfDll
    if (Test-Path $srcFf) { Copy-Item -Force $srcFf $FfDstDir }
  }
  foreach ($dllName in @(
    "vcruntime140.dll", "vcruntime140_1.dll",
    "msvcp140.dll", "msvcp140_1.dll", "msvcp140_2.dll",
    "msvcp140_atomic_wait.dll", "msvcp140_codecvt_ids.dll",
    "concrt140.dll"
  )) {
    $cand = Join-Path $VcRedistDir $dllName
    if (Test-Path $cand) {
      Copy-Item -Force $cand $FfDstDir
    }
  }
}

foreach ($relFile in $RuntimeFiles) {
  $src = Join-Path $RepoRoot $relFile
  if (Test-Path $src) {
    $dst = Join-Path $DstDir $relFile
    New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force | Out-Null
    Copy-Item -Force $src $dst
  }
}

foreach ($relDir in ($RuntimeDirs + @("shelves"))) {
  $src = Join-Path $RepoRoot $relDir
  if (Test-Path $src) {
    Copy-Item -Recurse -Force $src (Join-Path $DstDir $relDir)
  }
}
$AviutlDst = Join-Path $DstDir "engine/community/aviutl"
New-Item -ItemType Directory -Path (Join-Path $AviutlDst "compat") -Force | Out-Null
# PowerShell -Include requires a trailing wildcard on -Path unless -Recurse is set.
$AviutlCore = @(Get-ChildItem -Path (Join-Path $RepoRoot "engine/community/aviutl/*") -Include "*.lua","*.wgsl" -File)
if ($AviutlCore.Count -eq 0) {
  throw "Expected AviUtl .lua/.wgsl core assets in engine/community/aviutl/"
}
$AviutlCore | ForEach-Object {
  Copy-Item -Force $_.FullName $AviutlDst
}
Get-ChildItem -Path (Join-Path $RepoRoot "engine/community/aviutl/compat") -Filter "*.lua" -File | ForEach-Object {
  Copy-Item -Force $_.FullName (Join-Path $AviutlDst "compat")
}

# 3. Pure PowerShell PE32+ import-table DLL completeness audit (zero external dumpbin dependency)
function Get-PeImportedDlls {
  param([Parameter(Mandatory = $true)][string]$Path)
  $fs = [System.IO.File]::OpenRead($Path)
  $br = New-Object System.IO.BinaryReader($fs)
  try {
    if ($br.ReadUInt16() -ne 0x5A4D) { throw "Not a valid MZ/PE binary: $Path" }
    $fs.Position = 0x3C
    $peOffset = $br.ReadUInt32()
    $fs.Position = $peOffset
    if ($br.ReadUInt32() -ne 0x00004550) { throw "Missing PE signature: $Path" }
    $null = $br.ReadUInt16() # Machine
    $numSections = $br.ReadUInt16()
    $fs.Position = $peOffset + 20
    $optSize = $br.ReadUInt16()
    $optOffset = $peOffset + 24
    $fs.Position = $optOffset
    $magic = $br.ReadUInt16()
    if ($magic -eq 0x020B) {
      $numRvaOffset = $optOffset + 108
      $importDirOffset = $optOffset + 120
    } elseif ($magic -eq 0x010B) {
      $numRvaOffset = $optOffset + 92
      $importDirOffset = $optOffset + 104
    } else {
      throw ("Unsupported PE optional header magic 0x{0:X4}: {1}" -f $magic, $Path)
    }
    $fs.Position = $numRvaOffset
    if ($br.ReadUInt32() -lt 2) { return @() }
    $fs.Position = $importDirOffset
    $importRva = $br.ReadUInt32()
    if ($importRva -eq 0) { return @() }

    $sections = @()
    $secOffset = $optOffset + $optSize
    for ($i = 0; $i -lt $numSections; $i++) {
      $fs.Position = $secOffset + ($i * 40) + 8
      $sections += [pscustomobject]@{
        VirtualSize      = $br.ReadUInt32()
        VirtualAddress   = $br.ReadUInt32()
        SizeOfRawData    = $br.ReadUInt32()
        PointerToRawData = $br.ReadUInt32()
      }
    }
    $rvaToOff = {
      param([uint32]$Rva)
      foreach ($s in $sections) {
        if ($s.SizeOfRawData -gt 0 -and $Rva -ge $s.VirtualAddress -and ($Rva - $s.VirtualAddress) -lt $s.SizeOfRawData) {
          return [int64]$s.PointerToRawData + ([int64]$Rva - [int64]$s.VirtualAddress)
        }
      }
      return -1
    }

    $impOff = & $rvaToOff $importRva
    if ($impOff -lt 0) { return @() }
    $dlls = New-Object System.Collections.Generic.List[string]
    for ($idx = 0; ; $idx++) {
      $fs.Position = $impOff + ($idx * 20)
      $origThunk = $br.ReadUInt32()
      $timeStamp = $br.ReadUInt32()
      $fwdChain = $br.ReadUInt32()
      $nameRva = $br.ReadUInt32()
      $firstThunk = $br.ReadUInt32()
      if ($origThunk -eq 0 -and $timeStamp -eq 0 -and $fwdChain -eq 0 -and $nameRva -eq 0 -and $firstThunk -eq 0) { break }
      if ($nameRva -eq 0) { continue }
      $nameOff = & $rvaToOff $nameRva
      if ($nameOff -lt 0) { continue }
      $fs.Position = $nameOff
      $bytes = New-Object System.Collections.Generic.List[byte]
      while ($fs.Position -lt $fs.Length) {
        $b = $br.ReadByte()
        if ($b -eq 0) { break }
        $bytes.Add($b)
      }
      $dlls.Add([System.Text.Encoding]::ASCII.GetString($bytes.ToArray()))
    }
    return $dlls.ToArray()
  } finally {
    $br.Dispose()
    $fs.Dispose()
  }
}

$SystemDllExact = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($sysDll in @(
  "kernel32.dll", "user32.dll", "gdi32.dll", "advapi32.dll", "shell32.dll",
  "ole32.dll", "oleaut32.dll", "ws2_32.dll", "bcrypt.dll", "crypt32.dll",
  "dxgi.dll", "d3d11.dll", "d3d12.dll", "dcomp.dll", "dwmapi.dll",
  "uxtheme.dll", "shlwapi.dll", "comdlg32.dll", "imm32.dll", "winmm.dll",
  "ntdll.dll", "rpcrt4.dll", "secur32.dll", "version.dll", "psapi.dll",
  "dbghelp.dll", "ucrtbase.dll", "opengl32.dll", "setupapi.dll", "cfgmgr32.dll",
  "iphlpapi.dll", "netapi32.dll", "userenv.dll", "wintrust.dll", "evr.dll",
  "propsys.dll", "bcryptprimitives.dll", "dwrite.dll", "kernelbase.dll",
  "shcore.dll", "d2d1.dll", "d3dcompiler_47.dll", "comctl32.dll",
  "powrprof.dll", "avrt.dll", "msvcrt.dll", "dsound.dll", "mmdevapi.dll",
  "ksuser.dll", "dnsapi.dll", "ncrypt.dll", "mswsock.dll", "msimg32.dll",
  "oleacc.dll", "uiautomationcore.dll", "d3d9.dll", "dxva2.dll",
  "winhttp.dll", "normaliz.dll", "mpr.dll", "wtsapi32.dll", "gdiplus.dll",
  "combase.dll", "avicap32.dll"
)) {
  $null = $SystemDllExact.Add($sysDll)
}

function Test-IsWindowsSystemDll {
  param([string]$DllName)
  $lower = $DllName.ToLowerInvariant()
  return ($SystemDllExact.Contains($lower) -or
    $lower -like "api-ms-win-*" -or
    $lower -like "ext-ms-win-*" -or
    $lower -like "mf*.dll")
}

Write-Host "==> Auditing transitive PE32+ DLL imports across bundled executables and plugins"
$DstDirFull = [System.IO.Path]::GetFullPath($DstDir)
$BundledDllPaths = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
Get-ChildItem -Path $DstDir -Filter "*.dll" -File | ForEach-Object {
  $BundledDllPaths[$_.Name] = [System.IO.Path]::GetFullPath($_.FullName)
}

$AuditQueue = [System.Collections.Generic.Queue[hashtable]]::new()
$AuditVisited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$EnqueueAuditTarget = {
  param([string]$Path, [bool]$AllowRootFallback)
  if (Test-Path -LiteralPath $Path -PathType Leaf) {
    $full = [System.IO.Path]::GetFullPath($Path)
    $key = "$full|$AllowRootFallback"
    if ($AuditVisited.Add($key)) {
      $AuditQueue.Enqueue(@{ Path = $full; AllowRootFallback = $AllowRootFallback })
    }
  }
}

foreach ($seed in @(
  (Join-Path $DstDir "libmotolii.dll"),
  (Join-Path $DstDir "motolii.exe"),
  (Join-Path $DstDir "dxil.dll"),
  (Join-Path $DstDir "dxcompiler.dll")
)) {
  & $EnqueueAuditTarget $seed $true
}
foreach ($auxBin in ($AuxBins + @("dxil.dll", "dxcompiler.dll"))) {
  & $EnqueueAuditTarget (Join-Path $DstEngineOut $auxBin) $false
}
foreach ($ffBin in @("ffmpeg.exe", "ffprobe.exe")) {
  & $EnqueueAuditTarget (Join-Path $DstDir "engine/third_party/ffmpeg_lgpl/bin/$ffBin") $false
}
$GstPluginDstDir = Join-Path $DstDir "gstreamer-1.0"
if (Test-Path $GstPluginDstDir) {
  Get-ChildItem -Path $GstPluginDstDir -Filter "*.dll" -File | ForEach-Object {
    & $EnqueueAuditTarget $_.FullName $true
  }
}

$MissingDlls = New-Object System.Collections.Generic.List[string]
$MissingSeen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$AuditedCount = 0
while ($AuditQueue.Count -gt 0) {
  $item = $AuditQueue.Dequeue()
  $current = $item.Path
  $allowRoot = [bool]$item.AllowRootFallback
  $AuditedCount++
  $currentDir = Split-Path $current -Parent
  $relName = if ($current.StartsWith($DstDirFull, [System.StringComparison]::OrdinalIgnoreCase)) {
    $current.Substring($DstDirFull.Length).TrimStart('\', '/')
  } else {
    Split-Path $current -Leaf
  }
  $isNodeAddon = $current.EndsWith(".node", [System.StringComparison]::OrdinalIgnoreCase)
  foreach ($imp in (Get-PeImportedDlls -Path $current)) {
    if (Test-IsWindowsSystemDll $imp) { continue }
    # Node-API .node addons import symbols from the host node.exe process (/name:node.exe).
    if ($isNodeAddon -and $imp.Equals("node.exe", [System.StringComparison]::OrdinalIgnoreCase)) { continue }
    $resolved = $null
    $sameDirCand = Join-Path $currentDir $imp
    if (Test-Path -LiteralPath $sameDirCand -PathType Leaf) {
      $resolved = [System.IO.Path]::GetFullPath($sameDirCand)
    } elseif ($allowRoot -and -not $isNodeAddon -and $BundledDllPaths.ContainsKey($imp)) {
      $resolved = $BundledDllPaths[$imp]
    }
    if (-not $resolved) {
      $entry = "  $relName -> $imp"
      if ($MissingSeen.Add($entry)) {
        $MissingDlls.Add($entry)
      }
    } else {
      & $EnqueueAuditTarget $resolved ($allowRoot -and -not $isNodeAddon)
    }
  }
}
if ($MissingDlls.Count -gt 0) {
  throw ("Missing non-system imported DLLs in ${DstDir}:`n" + ($MissingDlls -join "`n"))
}
Write-Host ("OK: transitively audited {0} PE binaries, 0 missing non-system DLLs." -f $AuditedCount)

# 3b. Standalone GStreamer plugin smoke audit (matches macOS bundle_app.sh Step 6)
if ($env:MOTOLII_SKIP_GST_AUDIT -ne "1" -and (Test-Path $GstPluginDstDir) -and $env:GSTREAMER_1_0_ROOT_MSVC_X86_64) {
  $GstInspect = Join-Path $env:GSTREAMER_1_0_ROOT_MSVC_X86_64 "bin/gst-inspect-1.0.exe"
  if (Test-Path $GstInspect) {
    Write-Host "==> Auditing bundled GStreamer plugins in $GstPluginDstDir"
    $GstPluginAbs = [System.IO.Path]::GetFullPath($GstPluginDstDir)
    $TmpRegDir = Join-Path ([System.IO.Path]::GetTempPath()) ("motolii-gst-audit-" + [System.Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $TmpRegDir -Force | Out-Null
    $TmpReg = Join-Path $TmpRegDir "registry.bin"
    $AuditElems = @($Manifest.gstreamer_audit_elements | ForEach-Object {
      if ($_ -eq "osxaudiosink") { "wasapi2sink" } else { $_ }
    })
    $MissingElems = New-Object System.Collections.Generic.List[string]
    # Copy gst-inspect-1.0.exe into an empty temp dir so Windows never resolves DLLs from the host GStreamer bin dir.
    $TmpInspect = Join-Path $TmpRegDir "gst-inspect-1.0.exe"
    Copy-Item -Force $GstInspect $TmpInspect
    $prevPath = $env:PATH
    $prevPlugin = $env:GST_PLUGIN_PATH_1_0
    $prevSysPlugin = $env:GST_PLUGIN_SYSTEM_PATH_1_0
    $prevFork = $env:GST_REGISTRY_FORK
    $prevReg = $env:GST_REGISTRY_1_0
    $prevErr = $ErrorActionPreference
    try {
      $ErrorActionPreference = "Continue"
      $env:PATH = "$DstDirFull;C:\Windows\System32;C:\Windows"
      $env:GST_PLUGIN_PATH_1_0 = $GstPluginAbs
      $env:GST_PLUGIN_SYSTEM_PATH_1_0 = $GstPluginAbs
      $env:GST_REGISTRY_FORK = "no"
      $env:GST_REGISTRY_1_0 = $TmpReg
      foreach ($elem in $AuditElems) {
        $out = & $TmpInspect $elem 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0 -or $out.IndexOf($GstPluginAbs, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
          $MissingElems.Add($elem)
        }
      }
    } finally {
      $ErrorActionPreference = $prevErr
      $env:PATH = $prevPath
      $env:GST_PLUGIN_PATH_1_0 = $prevPlugin
      $env:GST_PLUGIN_SYSTEM_PATH_1_0 = $prevSysPlugin
      $env:GST_REGISTRY_FORK = $prevFork
      $env:GST_REGISTRY_1_0 = $prevReg
      Remove-Item -Recurse -Force $TmpRegDir -ErrorAction SilentlyContinue
    }
    if ($MissingElems.Count -gt 0) {
      throw ("Bundled GStreamer plugins failed smoke audit for elements: " + ($MissingElems -join " "))
    }
    Write-Host ("OK: all {0} critical GStreamer elements loaded strictly from {1}." -f $AuditElems.Count, $GstPluginAbs)
  }
}

# 4. Optional Authenticode signing when PFX or certificate thumbprint is configured
if ($env:MOTOLII_WIN_PFX -or $env:MOTOLII_WIN_CERT_THUMBPRINT) {
  $SignToolCmd = Get-Command "signtool.exe" -ErrorAction SilentlyContinue
  $SignTool = if ($SignToolCmd) { $SignToolCmd.Source } else { $null }
  if (-not $SignTool) {
    $SignTool = Get-ChildItem "C:\Program Files (x86)\Windows Kits\10\bin\*\x64\signtool.exe" -ErrorAction SilentlyContinue |
      Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
  }
  if (-not $SignTool) {
    throw "signtool.exe not found on PATH or in Windows 10 SDK"
  }
  $SignTargets = @((@(
    (Join-Path $DstDir "motolii.exe"),
    (Join-Path $DstDir "libmotolii.dll")
  ) + @($AuxBins | Where-Object { $_ -like "*.exe" } | ForEach-Object { Join-Path $DstEngineOut $_ })) | Where-Object { Test-Path $_ })

  Write-Host ("==> Authenticode signing {0} binaries via {1}" -f $SignTargets.Count, $SignTool)
  foreach ($bin in $SignTargets) {
    $signArgs = @("sign", "/fd", "SHA256", "/tr", "http://timestamp.digicert.com", "/td", "SHA256")
    if ($env:MOTOLII_WIN_PFX) {
      $signArgs += @("/f", $env:MOTOLII_WIN_PFX)
      if ($env:MOTOLII_WIN_PFX_PASSWORD) {
        $signArgs += @("/p", $env:MOTOLII_WIN_PFX_PASSWORD)
      }
    } else {
      $signArgs += @("/sha1", $env:MOTOLII_WIN_CERT_THUMBPRINT)
    }
    $signArgs += $bin
    & $SignTool @signArgs
    if ($LASTEXITCODE -ne 0) {
      throw "signtool.exe failed for $bin (exit code $LASTEXITCODE)"
    }
  }
  Write-Host "OK: Authenticode signing completed."
}

Write-Host "==> Done: $DstDir"
