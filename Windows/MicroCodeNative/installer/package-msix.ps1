# Packages a .NET 8 Windows Native publish folder (out-ci) into a Microsoft Store MSIX package:
#   Dotmini_MicroCode_Windows_x64.msix
#
# When uploaded to Microsoft Partner Center, Microsoft signs the MSIX package automatically with
# Microsoft's Store certificate (no paid EV code-signing certificate required).
# Pass -Sign only for local sideload testing when WINDOWS_CERT_PFX_BASE64 is configured.
#
# Usage:
#   pwsh Windows/MicroCodeNative/installer/package-msix.ps1 -Version 2.5.52 -BuildDir out-ci -DistDir dist
param(
    [string]$Version = '2.5.54',
    [string]$BuildDir = 'out-ci',
    [string]$DistDir = 'dist',
    [string]$PackageName = '',
    [string]$Publisher = '',
    [string]$DisplayName = 'MicroCode',
    [string]$PublisherDisplayName = '',
    [switch]$Sign
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$installerDir = $PSScriptRoot
$nativeDir = Split-Path -Parent $installerDir
$storeDir = Join-Path $nativeDir 'store'
$build = (Resolve-Path (Join-Path $nativeDir $BuildDir)).Path
New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
$dist = (Resolve-Path $DistDir).Path

if ([string]::IsNullOrWhiteSpace($PackageName)) {
    $PackageName = if (-not [string]::IsNullOrWhiteSpace($env:MS_STORE_PACKAGE_NAME)) { $env:MS_STORE_PACKAGE_NAME.Trim() } else { 'dotmini.MicroCode' }
}
if ([string]::IsNullOrWhiteSpace($Publisher)) {
    $Publisher = if (-not [string]::IsNullOrWhiteSpace($env:MS_STORE_PUBLISHER)) { $env:MS_STORE_PUBLISHER.Trim() } else { 'CN=1B6DA620-101F-4E25-9E38-1BD704FD5EEA' }
}
if ([string]::IsNullOrWhiteSpace($PublisherDisplayName)) {
    $PublisherDisplayName = if (-not [string]::IsNullOrWhiteSpace($env:MS_STORE_PUBLISHER_DISPLAY_NAME)) { $env:MS_STORE_PUBLISHER_DISPLAY_NAME.Trim() } else { 'dotmini' }
}

# Microsoft Store MSIX requires strictly 4-part numeric version "Major.Minor.Build.0" with Major >= 1
# (the 4th digit is reserved by the Microsoft Store).
$core = ($Version -split '[-+]')[0]
if ($core -match '^(\d+)\.(\d+)\.(\d+)(\.\d+)?$') {
    $maj = [int]$Matches[1]; $min = [int]$Matches[2]; $bld = [int]$Matches[3]
    if ($maj -lt 1) { $maj = 1 }
    $msixVersion = "$maj.$min.$bld.0"
}
else {
    $runNum = 1
    if ($Version -match '(\d+)') { $runNum = [Math]::Min(65534, [Math]::Max(1, [int]$Matches[1])) }
    $msixVersion = "2.5.$runNum.0"
}

if (-not (Test-Path (Join-Path $build 'MicroCode.exe'))) {
    throw "missing MicroCode.exe in $build (run dotnet publish first)"
}
$appIcon = Join-Path $nativeDir 'assets\AppIcon.png'
if (-not (Test-Path $appIcon)) {
    throw "missing AppIcon.png at $appIcon"
}
$templateManifest = Join-Path $storeDir 'AppxManifest.template.xml'
if (-not (Test-Path $templateManifest)) {
    throw "missing AppxManifest.template.xml at $templateManifest"
}

$msixName = 'Dotmini_MicroCode_Windows_x64.msix'
$msixPath = Join-Path $dist $msixName
$tmpBase = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
$stageDir = Join-Path $tmpBase ('mc-msix-' + [Guid]::NewGuid().ToString('N'))
$priStageDir = Join-Path $tmpBase ('mc-msix-pri-' + [Guid]::NewGuid().ToString('N'))
$assetsDir = Join-Path $stageDir 'Assets'
$priConfigPath = Join-Path $tmpBase ('mc-priconfig-' + [Guid]::NewGuid().ToString('N') + '.xml')

function Escape-Xml([string]$val) {
    return [System.Security.SecurityElement]::Escape($val)
}

Write-Host "Packaging Microsoft Store MSIX: $msixName (Identity=$PackageName, Version=$msixVersion)"

try {
    New-Item -ItemType Directory -Force -Path $assetsDir | Out-Null

    # 1. Stage runtime payload (excluding obj, .pdb, tests, install logs)
    $items = Get-ChildItem -Path $build | Where-Object {
        $_.Name -ne 'obj' -and $_.Extension -ne '.pdb' -and $_.Name -notlike '*Tests.exe' -and $_.Name -notlike '*.lastcodeanalysissucceeded'
    }
    foreach ($item in $items) {
        Copy-Item -Path $item.FullName -Destination (Join-Path $stageDir $item.Name) -Recurse -Force
    }

    # 2. Locate Windows 10/11 SDK tools (makeappx.exe + makepri.exe)
    $kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    $makeappx = Get-ChildItem $kits -Recurse -Filter makeappx.exe -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '\\x64\\' } | Sort-Object FullName -Descending | Select-Object -First 1
    if (-not $makeappx) {
        $cmd = Get-Command makeappx.exe -ErrorAction SilentlyContinue
        if ($cmd) { $makeappx = Get-Item $cmd.Source }
    }
    if (-not $makeappx) {
        throw 'makeappx.exe not found in Windows 10/11 SDK (install Windows SDK Desktop Tools)'
    }
    $sdkBinDir = Split-Path -Parent $makeappx.FullName
    $makepri = Join-Path $sdkBinDir 'makepri.exe'
    $hasMakepri = Test-Path $makepri
    Write-Host "Using $($makeappx.FullName) (makepri=$hasMakepri)"

    # 3. Generate crisp Store Visual Assets from assets\AppIcon.png via Windows PowerShell 5.1 System.Drawing
    #    (avoids .NET 8 pwsh System.Drawing.Common dependency on Windows runners)
    $genScript = Join-Path $tmpBase ('mc-gen-assets-' + [Guid]::NewGuid().ToString('N') + '.ps1')
    $genCode = @'
param([string]$IconPath, [string]$OutDir, [int]$IncludeQualifiers = 1)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
function Save-Tile([System.Drawing.Image]$src, [string]$name, [int]$w, [int]$h, [bool]$darkBg, [double]$scale) {
    $bmp = New-Object System.Drawing.Bitmap($w, $h, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    try {
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try {
            $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
            if ($darkBg) { $g.Clear([System.Drawing.Color]::FromArgb(255, 10, 10, 12)) } else { $g.Clear([System.Drawing.Color]::Transparent) }
            $side = [int][Math]::Round([Math]::Min($w, $h) * $scale)
            if ($side -lt 1) { $side = 1 }
            $x = [int][Math]::Floor(($w - $side) / 2.0)
            $y = [int][Math]::Floor(($h - $side) / 2.0)
            $g.DrawImage($src, $x, $y, $side, $side)
        } finally { $g.Dispose() }
        $bmp.Save((Join-Path $OutDir $name), [System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $bmp.Dispose() }
}
$src = [System.Drawing.Image]::FromFile($IconPath)
try {
    # Base 100% scale tiles (referenced by AppxManifest.xml)
    Save-Tile $src 'StoreLogo.png' 50 50 $false 0.92
    Save-Tile $src 'Square44x44Logo.png' 44 44 $false 0.92
    Save-Tile $src 'Square150x150Logo.png' 150 150 $false 0.68
    Save-Tile $src 'Wide310x150Logo.png' 310 150 $true 0.66
    Save-Tile $src 'SplashScreen.png' 620 300 $true 0.56
    if ($IncludeQualifiers -ne 0) {
        # HiDPI scale-200 & unplated taskbar targetsize assets (indexed into resources.pri by makepri.exe)
        Save-Tile $src 'StoreLogo.scale-200.png' 100 100 $false 0.92
        Save-Tile $src 'Square44x44Logo.scale-200.png' 88 88 $false 0.92
        Save-Tile $src 'Square44x44Logo.targetsize-48.png' 48 48 $false 0.94
        Save-Tile $src 'Square44x44Logo.targetsize-256.png' 256 256 $false 0.94
        Save-Tile $src 'Square44x44Logo.altform-unplated_targetsize-48.png' 48 48 $false 0.94
        Save-Tile $src 'Square44x44Logo.altform-unplated_targetsize-256.png' 256 256 $false 0.94
        Save-Tile $src 'Square150x150Logo.scale-200.png' 300 300 $false 0.68
        Save-Tile $src 'Wide310x150Logo.scale-200.png' 620 300 $true 0.66
        Save-Tile $src 'SplashScreen.scale-200.png' 1240 600 $true 0.56
    }
} finally { $src.Dispose() }
'@
    [IO.File]::WriteAllText($genScript, $genCode, [Text.UTF8Encoding]::new($false))
    $qualFlag = if ($hasMakepri) { 1 } else { 0 }
    try {
        & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $genScript -IconPath $appIcon -OutDir $assetsDir -IncludeQualifiers $qualFlag
        if ($LASTEXITCODE -ne 0) { throw "Store PNG asset generation failed (exit $LASTEXITCODE)" }
    }
    finally {
        if (Test-Path $genScript) { Remove-Item $genScript -Force -ErrorAction SilentlyContinue }
    }

    # 4. Stamp AppxManifest.xml
    $manifestXml = [IO.File]::ReadAllText($templateManifest, [Text.Encoding]::UTF8)
    $manifestXml = $manifestXml.Replace('__PACKAGE_NAME__', (Escape-Xml $PackageName))
    $manifestXml = $manifestXml.Replace('__PUBLISHER__', (Escape-Xml $Publisher))
    $manifestXml = $manifestXml.Replace('__VERSION__', (Escape-Xml $msixVersion))
    $manifestXml = $manifestXml.Replace('__DISPLAY_NAME__', (Escape-Xml $DisplayName))
    $manifestXml = $manifestXml.Replace('__PUBLISHER_DISPLAY_NAME__', (Escape-Xml $PublisherDisplayName))
    $manifestPath = Join-Path $stageDir 'AppxManifest.xml'
    [IO.File]::WriteAllText($manifestPath, $manifestXml, [Text.UTF8Encoding]::new($false))

    # 5. Compile ONE unified resources.pri with makepri.exe from an isolated Assets-only staging root
    #    so .NET WPF satellite DLL folders (de/, fr/, zh-Hans/) and BuiltinSkills/ are not mis-indexed as MRT languages,
    #    and strip <packaging> auto-split so makepri never emits split resources.scale-*.pri files (rejected in standalone .msix).
    if ($hasMakepri) {
        New-Item -ItemType Directory -Force -Path $priStageDir | Out-Null
        Copy-Item -Path $manifestPath -Destination (Join-Path $priStageDir 'AppxManifest.xml') -Force
        Copy-Item -Path $assetsDir -Destination (Join-Path $priStageDir 'Assets') -Recurse -Force
        & $makepri createconfig /cf $priConfigPath /dq en-US /pv 10.0.0 /o | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "makepri createconfig failed (exit $LASTEXITCODE)" }
        [xml]$priXml = Get-Content -Raw -Path $priConfigPath
        foreach ($pkgNode in @($priXml.SelectNodes('//packaging'))) {
            if ($null -ne $pkgNode -and $null -ne $pkgNode.ParentNode) {
                [void]$pkgNode.ParentNode.RemoveChild($pkgNode)
            }
        }
        $priXml.Save($priConfigPath)
        & $makepri new /pr $priStageDir /cf $priConfigPath /mn (Join-Path $priStageDir 'AppxManifest.xml') /of (Join-Path $stageDir 'resources.pri') /o | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "makepri new failed (exit $LASTEXITCODE)" }
    }

    # 6. Pack MSIX archive with makeappx.exe
    if (Test-Path $msixPath) { Remove-Item $msixPath -Force }
    & $makeappx.FullName pack /o /v /d $stageDir /p $msixPath
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $msixPath)) {
        throw "makeappx pack failed (exit $LASTEXITCODE)"
    }

    # 7. Optional signing for local sideload testing (Microsoft Store signs uploaded MSIX automatically)
    if ($Sign -and -not [string]::IsNullOrEmpty($env:WINDOWS_CERT_PFX_BASE64)) {
        $pfx = Join-Path $tmpBase ('mc-msix-sign-' + [Guid]::NewGuid().ToString('N') + '.pfx')
        try {
            [IO.File]::WriteAllBytes($pfx, [Convert]::FromBase64String($env:WINDOWS_CERT_PFX_BASE64))
            $env:WINDOWS_CERT_PFX_PATH = $pfx
            $signtool = Join-Path $sdkBinDir 'signtool.exe'
            if (Test-Path $signtool) {
                $env:SIGNTOOL = $signtool
                & (Join-Path $installerDir 'sign.ps1') -File $msixPath
            }
        }
        finally {
            if (Test-Path $pfx) { Remove-Item $pfx -Force -ErrorAction SilentlyContinue }
        }
    }

    # 8. Verify MSIX archive structure (OPCF / ZIP)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($msixPath)
    try {
        $entries = $zip.Entries | ForEach-Object { $_.FullName.Replace('\', '/') }
        $required = @('AppxManifest.xml', 'MicroCode.exe', 'Assets/StoreLogo.png', 'Assets/Square44x44Logo.png', 'Assets/Square150x150Logo.png', 'Assets/Wide310x150Logo.png', 'Assets/SplashScreen.png')
        if ($hasMakepri) {
            $required += 'resources.pri'
            $priFiles = @($entries | Where-Object { $_ -like '*.pri' })
            if ($priFiles.Count -ne 1 -or $priFiles[0] -ne 'resources.pri') {
                throw "MSIX VERIFY FAIL: expected single unified resources.pri, found: $($priFiles -join ', ')"
            }
        }
        foreach ($req in $required) {
            if (-not ($entries -contains $req)) {
                throw "MSIX VERIFY FAIL: missing required entry '$req'"
            }
        }
        Write-Host "MSIX VERIFY PASS: $($entries.Count) entries packed cleanly into $msixPath"
    }
    finally { $zip.Dispose() }

    # 9. Append MSIX SHA-256 to SHA256SUMS-windows.txt
    $sumsPath = Join-Path $dist 'SHA256SUMS-windows.txt'
    $msixHash = (Get-FileHash $msixPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $existingLines = @()
    if (Test-Path $sumsPath) {
        $existingLines = (Get-Content $sumsPath) | Where-Object { $_ -notmatch [Regex]::Escape($msixName) -and -not [string]::IsNullOrWhiteSpace($_) }
    }
    $allLines = @($existingLines) + @("$msixHash  $msixName")
    [IO.File]::WriteAllText($sumsPath, (($allLines -join "`n") + "`n"), [Text.Encoding]::ASCII)
    Write-Host "MSIX SHA256: $msixHash  $msixName"
    Write-Host ("MSIX Size:   {0:N0} bytes" -f (Get-Item $msixPath).Length)
}
finally {
    if (Test-Path $priConfigPath) { Remove-Item $priConfigPath -Force -ErrorAction SilentlyContinue }
    if (Test-Path $priStageDir) { Remove-Item $priStageDir -Recurse -Force -ErrorAction SilentlyContinue }
    if (Test-Path $stageDir) { Remove-Item $stageDir -Recurse -Force -ErrorAction SilentlyContinue }
}
