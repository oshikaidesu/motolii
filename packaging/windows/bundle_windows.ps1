# Packages a self-contained Windows Release directory for Motolii (ready for Velopack `vpk pack`).
# Usage: pwsh packaging/windows/bundle_windows.ps1 [-SrcDir app/build/windows/x64/runner/Release] [-DstDir app/build/release/windows]
param(
  [string]$SrcDir = "",
  [string]$DstDir = ""
)

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path "$PSScriptRoot/../..").Path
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
    $Plugins = @(
      "gstcoreelements.dll", "gstplayback.dll", "gsttypefindfunctions.dll",
      "gstisomp4.dll", "gstlibav.dll", "gstaudioconvert.dll",
      "gstaudioresample.dll", "gstvideoconvertscale.dll", "gstapp.dll",
      "gstwavparse.dll", "gstmediafoundation.dll", "gstwasapi.dll",
      "gstwasapi2.dll", "gstdirectsound.dll", "gstautodetect.dll",
      "gstaudiofx.dll", "gstfreeverb.dll", "gstvolume.dll", "gstaudioparsers.dll",
      "gstaudiovisualizers.dll", "gstmatroska.dll", "gstogg.dll", "gstvorbis.dll",
      "gstopus.dll", "gstpng.dll", "gstjpeg.dll", "gstvideoparsersbad.dll",
      "gstspectrum.dll", "gstlevel.dll", "gstmidi.dll",
      "gstequalizer.dll", "gstvideorate.dll"
    )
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

foreach ($auxBin in @("motolii_ae_worker.exe", "dawn.node", "angle.node")) {
  $auxSrc = Join-Path $EngineOut $auxBin
  if (Test-Path $auxSrc) {
    Copy-Item -Force $auxSrc $DstEngineOut
  }
}

# Copy MSVC runtime DLLs so users without the VC++ Redistributable can launch immediately
$VcRedistDirs = @()
if ($env:VCToolsRedistDir) {
  $VcRedistDirs += Join-Path $env:VCToolsRedistDir "x64/Microsoft.VC143.CRT"
  $VcRedistDirs += Join-Path $env:VCToolsRedistDir "x64/Microsoft.VC142.CRT"
}
$VcRedistDirs += "C:\Windows\System32"
foreach ($dllName in @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll", "msvcp140_1.dll", "msvcp140_2.dll", "concrt140.dll")) {
  foreach ($dir in $VcRedistDirs) {
    $cand = Join-Path $dir $dllName
    if (Test-Path $cand) {
      Copy-Item -Force $cand $DstDir
      break
    }
  }
}

# 2. Bundle Filament materials, IBL/skybox rooms, LGPL ffmpeg, runtime JS/data assets, and shelves/
$DstWebGpu = Join-Path $DstEngineOut "filament_webgpu"
New-Item -ItemType Directory -Path $DstWebGpu -Force | Out-Null
Get-ChildItem -Path (Join-Path $EngineOut "filament_webgpu") -Filter "*.filamat" | ForEach-Object {
  Copy-Item -Force $_.FullName $DstWebGpu
}
foreach ($room in @("small_studio", "studio", "lightroom", "studio_small_02_2k", "graffiti_shelter_2k", "parking_garage_2k", "pillars_2k", "venetian_crossroads_2k")) {
  $roomSrc = Join-Path $EngineOut $room
  if (Test-Path $roomSrc) {
    Copy-Item -Recurse -Force $roomSrc (Join-Path $DstEngineOut $room)
  }
}

foreach ($ffBin in @("ffmpeg.exe", "ffprobe.exe")) {
  $ffSrc = Join-Path $RepoRoot "engine/third_party/ffmpeg_lgpl/bin/$ffBin"
  if (Test-Path $ffSrc) {
    $ffDst = Join-Path $DstDir "engine/third_party/ffmpeg_lgpl/bin"
    New-Item -ItemType Directory -Path $ffDst -Force | Out-Null
    Copy-Item -Force $ffSrc $ffDst
  }
}

foreach ($relFile in @(
  "engine/third_party/js/p5/p5.min.js",
  "engine/third_party/js/three/shader_chunks.json",
  "engine/third_party/anime/anime.umd.min.js",
  "engine/third_party/midi_roll/PianoRollSvg.js"
)) {
  $src = Join-Path $RepoRoot $relFile
  if (Test-Path $src) {
    $dst = Join-Path $DstDir $relFile
    New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force | Out-Null
    Copy-Item -Force $src $dst
  }
}

foreach ($relDir in @(
  "engine/third_party/wordnet_ja",
  "engine/third_party/noto_sans_jp",
  "shelves"
)) {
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
  "combase.dll"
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

$AuditQueue = [System.Collections.Generic.Queue[string]]::new()
$AuditVisited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$EnqueueAuditTarget = {
  param([string]$Path)
  if (Test-Path -LiteralPath $Path -PathType Leaf) {
    $full = [System.IO.Path]::GetFullPath($Path)
    if ($AuditVisited.Add($full)) {
      $AuditQueue.Enqueue($full)
    }
  }
}

$BundledAeWorker = Join-Path $DstEngineOut "motolii_ae_worker.exe"
foreach ($seed in @(
  (Join-Path $DstDir "libmotolii.dll"),
  (Join-Path $DstDir "motolii.exe"),
  $BundledAeWorker,
  (Join-Path $DstEngineOut "dawn.node"),
  (Join-Path $DstEngineOut "angle.node"),
  (Join-Path $DstDir "engine/third_party/ffmpeg_lgpl/bin/ffmpeg.exe"),
  (Join-Path $DstDir "engine/third_party/ffmpeg_lgpl/bin/ffprobe.exe")
)) {
  & $EnqueueAuditTarget $seed
}
$GstPluginDstDir = Join-Path $DstDir "gstreamer-1.0"
if (Test-Path $GstPluginDstDir) {
  Get-ChildItem -Path $GstPluginDstDir -Filter "*.dll" -File | ForEach-Object {
    & $EnqueueAuditTarget $_.FullName
  }
}

$MissingDlls = New-Object System.Collections.Generic.List[string]
$MissingSeen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$AuditedCount = 0
while ($AuditQueue.Count -gt 0) {
  $current = $AuditQueue.Dequeue()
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
    } elseif (-not $isNodeAddon -and $BundledDllPaths.ContainsKey($imp)) {
      $resolved = $BundledDllPaths[$imp]
    }
    if (-not $resolved) {
      $entry = "  $relName -> $imp"
      if ($MissingSeen.Add($entry)) {
        $MissingDlls.Add($entry)
      }
    } elseif ($AuditVisited.Add($resolved)) {
      $AuditQueue.Enqueue($resolved)
    }
  }
}
if ($MissingDlls.Count -gt 0) {
  throw ("Missing non-system imported DLLs in ${DstDir}:`n" + ($MissingDlls -join "`n"))
}
Write-Host ("OK: transitively audited {0} PE binaries, 0 missing non-system DLLs." -f $AuditedCount)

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
  $SignTargets = @(@(
    (Join-Path $DstDir "motolii.exe"),
    (Join-Path $DstDir "libmotolii.dll"),
    $BundledAeWorker
  ) | Where-Object { Test-Path $_ })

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
