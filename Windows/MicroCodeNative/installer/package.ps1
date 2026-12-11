# Packages a build.cmd output folder into the Windows release assets:
#   Dotmini_MicroCode_Windows_x64_Setup.exe   per-user Inno Setup installer (no admin)
#   Dotmini_MicroCode_Windows_x64.zip         portable MicroCode.exe + config + icon
#   SHA256SUMS-windows.txt                    "<sha256>  <file>" for both (the in-app updater verifies against it)
# Signs MicroCode.exe, the installer and the uninstaller only when WINDOWS_CERT_PFX_BASE64 is set (see README).
# -SmokeTest installs, upgrades in place and uninstalls the result for the current user and checks shortcuts and registry.
#
#   pwsh Windows/MicroCodeNative/installer/package.ps1 -Version 2.5.47 -BuildDir out-ci -DistDir dist -SmokeTest
param(
    [string]$Version = 'dev',
    [string]$BuildDir = 'out-ci',     # relative to Windows/MicroCodeNative
    [string]$DistDir = 'dist',        # relative to the current directory
    [switch]$SmokeTest
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$installerDir = $PSScriptRoot
$nativeDir = Split-Path -Parent $installerDir
$build = (Resolve-Path (Join-Path $nativeDir $BuildDir)).Path
New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
$dist = (Resolve-Path $DistDir).Path
$setupName = 'Dotmini_MicroCode_Windows_x64_Setup.exe'
$zipName = 'Dotmini_MicroCode_Windows_x64.zip'
$sumsName = 'SHA256SUMS-windows.txt'

# x.y.z[.w] before any -suffix, else 0.0.0.0 (same rule as build.cmd)
$core = ($Version -split '[-+]')[0]
if ($core -match '^\d+\.\d+\.\d+$') { $numeric = "$core.0" }
elseif ($core -match '^\d+\.\d+\.\d+\.\d+$') { $numeric = $core }
else { $numeric = '0.0.0.0' }
Write-Host "Packaging MicroCode $Version (file version $numeric) from $build"

if (-not (Test-Path (Join-Path $build 'MicroCode.exe'))) { throw "missing MicroCode.exe in $build (run build.cmd or dotnet publish first)" }
$hasConfig = (Test-Path (Join-Path $build 'MicroCode.exe.config')) -or (Test-Path (Join-Path $build 'MicroCode.runtimeconfig.json'))
if (-not $hasConfig) { throw "missing MicroCode.exe.config or MicroCode.runtimeconfig.json in $build" }

# ── optional code signing ──────────────────────────────────────────────────
$sign = -not [string]::IsNullOrEmpty($env:WINDOWS_CERT_PFX_BASE64)
$pfx = $null
$signScript = Join-Path $installerDir 'sign.ps1'
try {
    if ($sign) {
        $tmp = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
        $pfx = Join-Path $tmp ('mc-sign-' + [Guid]::NewGuid().ToString('N') + '.pfx')
        [IO.File]::WriteAllBytes($pfx, [Convert]::FromBase64String($env:WINDOWS_CERT_PFX_BASE64))
        $env:WINDOWS_CERT_PFX_PATH = $pfx
        $kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
        $tool = Get-ChildItem $kits -Recurse -Filter signtool.exe -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\x64\\' } | Sort-Object FullName -Descending | Select-Object -First 1
        if (-not $tool) { throw 'signtool.exe not found in the Windows SDK' }
        $env:SIGNTOOL = $tool.FullName
        Write-Host "Code signing enabled ($($env:SIGNTOOL))"
        & $signScript -File (Join-Path $build 'MicroCode.exe')
    }
    else {
        Write-Host 'Code signing skipped: WINDOWS_CERT_PFX_BASE64 is not set.'
    }

    # ── installer ──────────────────────────────────────────────────────────
    $candidates = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
        (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
    )
    $iscc = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $iscc) { $cmd = Get-Command ISCC.exe -ErrorAction SilentlyContinue; if ($cmd) { $iscc = $cmd.Source } }
    if (-not $iscc) {
        Write-Host 'Inno Setup not found; installing it with Chocolatey'
        choco install innosetup -y --no-progress | Out-Host
        $iscc = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    }
    if (-not $iscc) { throw 'Inno Setup 6 (ISCC.exe) is not available' }
    Write-Host "Using $iscc"
    $isccArgs = @("/DAppVersion=$Version", "/DNumericVersion=$numeric", "/DSourceDir=$build", "/DOutputDir=$dist")
    if ($sign) {
        $isccArgs += '/DSIGN'
        # Inno replaces $q with a quote and $f with the quoted file to sign. Prefer PowerShell 7: Windows PowerShell 5.1
        # mangles native arguments that contain double quotes (e.g. in the certificate password).
        $psExe = 'powershell.exe'
        $pwsh = Get-Command pwsh.exe -ErrorAction SilentlyContinue
        if ($pwsh) { $psExe = $pwsh.Source }
        $isccArgs += ('/Smcsign=$q' + $psExe + '$q -NoProfile -ExecutionPolicy Bypass -File $q' + $signScript + '$q -File $f')
    }
    & $iscc @isccArgs (Join-Path $installerDir 'MicroCode.iss')
    if ($LASTEXITCODE -ne 0) { throw "ISCC failed ($LASTEXITCODE)" }
}
finally {
    if ($pfx -and (Test-Path $pfx)) { Remove-Item $pfx -Force -ErrorAction SilentlyContinue }
}
$setup = Join-Path $dist $setupName
if (-not (Test-Path $setup)) { throw "installer not produced: $setup" }

# ── portable zip (includes MicroCode.exe, microcode_core.dll, BuiltinSkills\, and .NET 8 runtime files if present) ──
$zip = Join-Path $dist $zipName
$items = Get-ChildItem -Path $build | Where-Object { $_.Name -ne 'obj' -and $_.Extension -ne '.pdb' -and $_.Name -notlike '*Tests.exe' }
Compress-Archive -Path ($items | ForEach-Object { $_.FullName }) -DestinationPath $zip -Force

# ── checksums (LF line endings so `sha256sum -c` works too) ─────────────────
$lines = foreach ($n in @($zipName, $setupName)) {
    $h = (Get-FileHash (Join-Path $dist $n) -Algorithm SHA256).Hash.ToLowerInvariant()
    "$h  $n"
}
[IO.File]::WriteAllText((Join-Path $dist $sumsName), (($lines -join "`n") + "`n"), [Text.Encoding]::ASCII)
Get-Content (Join-Path $dist $sumsName) | Write-Host

# ── smoke test: install, upgrade in place, uninstall ───────────────────────
if ($SmokeTest) {
    $appId = '{707F79C6-8265-4E34-99DD-C194259DAE04}_is1'
    $uninstKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$appId"
    $installDir = Join-Path $env:LOCALAPPDATA 'Programs\MicroCode'
    $exe = Join-Path $installDir 'MicroCode.exe'
    $startLnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'MicroCode.lnk'
    $desktopLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'MicroCode.lnk'
    function Assert($ok, $what) { if (-not $ok) { throw "SMOKE FAIL: $what" } else { Write-Host "SMOKE PASS: $what" } }
    function Install-Once($label) {
        $log = Join-Path $dist "install-$label.log"
        $p = Start-Process -FilePath $setup -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$log`"") -Wait -PassThru
        Assert ($p.ExitCode -eq 0) "installer ($label) exit code 0 (got $($p.ExitCode))"
    }
    Install-Once 'first'
    Assert (Test-Path $exe) "MicroCode.exe installed per-user in $installDir"
    if (Test-Path (Join-Path $build 'microcode_core.dll')) {
        Assert (Test-Path (Join-Path $installDir 'microcode_core.dll')) 'Rust microcode_core.dll installed'
    }
    if (Test-Path (Join-Path $build 'BuiltinSkills')) {
        Assert (Test-Path (Join-Path $installDir 'BuiltinSkills')) 'BuiltinSkills bundled in install dir'
    }
    $vi = (Get-Item $exe).VersionInfo
    Assert ($vi.ProductVersion -eq $Version) "exe product version is $Version (got $($vi.ProductVersion))"
    Assert ($vi.FileVersion -eq $numeric) "exe file version is $numeric (got $($vi.FileVersion))"
    Assert (Test-Path $startLnk) 'Start menu shortcut'
    Assert (Test-Path $desktopLnk) 'desktop shortcut'
    $cmdLine = (Get-ItemProperty 'HKCU:\Software\Classes\microcode\shell\open\command').'(default)'
    Assert ($cmdLine -like "*$installDir\MicroCode.exe*%1*") "microcode:// protocol handler ($cmdLine)"
    Assert ((Get-ItemProperty 'HKCU:\Software\Classes\microcode').'URL Protocol' -eq '') 'microcode:// is a URL protocol'
    Assert ((Get-ItemProperty 'HKCU:\Software\Classes\.mic').'(default)' -eq 'MicroCode.Notebook') '.mic association'
    $u = Get-ItemProperty $uninstKey
    Assert ($u.DisplayVersion -eq $Version) "uninstall entry with DisplayVersion $Version"
    Install-Once 'upgrade'
    $entries = @(Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' | Where-Object { $_.PSChildName -eq $appId })
    Assert ($entries.Count -eq 1 -and (Test-Path $exe)) 'upgrade in place keeps one install (same AppId)'
    $unins = Join-Path $installDir 'unins000.exe'
    Assert (Test-Path $unins) 'uninstaller present'
    if ($sign) {
        foreach ($f in @($exe, $unins)) { Assert ((Get-AuthenticodeSignature $f).Status -eq 'Valid') "installed $(Split-Path -Leaf $f) is signed" }
    }
    Start-Process -FilePath $unins -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') -Wait | Out-Null
    # the uninstaller re-launches itself from %TEMP%; wait for it to finish
    for ($i = 0; $i -lt 60 -and ((Test-Path $exe) -or (Test-Path $uninstKey)); $i++) { Start-Sleep -Seconds 1 }
    Assert (-not (Test-Path $exe)) 'uninstall removes MicroCode.exe'
    Assert (-not (Test-Path $uninstKey)) 'uninstall removes the uninstall entry'
    Assert (-not (Test-Path 'HKCU:\Software\Classes\microcode')) 'uninstall removes the microcode:// handler'
    Assert (-not (Test-Path $startLnk)) 'uninstall removes the Start menu shortcut'
    Remove-Item (Join-Path $dist 'install-*.log') -ErrorAction SilentlyContinue
}
Write-Host "Windows assets in ${dist}:"
Get-ChildItem $dist | ForEach-Object { Write-Host ("  {0,-45} {1,12:N0} bytes" -f $_.Name, $_.Length) }
