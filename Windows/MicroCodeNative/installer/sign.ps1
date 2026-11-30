# Authenticode-signs one file. Called by package.ps1 for MicroCode.exe and by Inno Setup (SignTool=mcsign) for the
# installer and uninstaller. Reads everything from the environment so the password never appears on a command line:
#   SIGNTOOL               full path to signtool.exe (package.ps1 finds it in the Windows SDK)
#   WINDOWS_CERT_PFX_PATH  the .pfx decoded from the WINDOWS_CERT_PFX_BASE64 secret
#   WINDOWS_CERT_PASSWORD  the .pfx password secret
#   WINDOWS_TIMESTAMP_URL  optional RFC 3161 timestamp server (default http://timestamp.digicert.com)
param([Parameter(Mandatory = $true)][string]$File)
$ErrorActionPreference = 'Stop'
if (-not $env:SIGNTOOL -or -not (Test-Path $env:SIGNTOOL)) { throw "sign.ps1: SIGNTOOL is not set" }
if (-not $env:WINDOWS_CERT_PFX_PATH -or -not (Test-Path $env:WINDOWS_CERT_PFX_PATH)) { throw "sign.ps1: WINDOWS_CERT_PFX_PATH is not set" }
$ts = if ($env:WINDOWS_TIMESTAMP_URL) { $env:WINDOWS_TIMESTAMP_URL } else { 'http://timestamp.digicert.com' }
$signArgs = @('sign', '/fd', 'sha256', '/f', $env:WINDOWS_CERT_PFX_PATH)
if ($env:WINDOWS_CERT_PASSWORD) { $signArgs += @('/p', $env:WINDOWS_CERT_PASSWORD) }
$signArgs += @('/tr', $ts, '/td', 'sha256', '/d', 'MicroCode', '/du', 'https://github.com/Dotmini/microcode', $File)
for ($attempt = 1; $attempt -le 3; $attempt++) {
    & $env:SIGNTOOL @signArgs | Out-Host
    if ($LASTEXITCODE -eq 0) { break }
    if ($attempt -eq 3) { throw "signtool sign failed ($LASTEXITCODE) for $File" }
    Start-Sleep -Seconds (5 * $attempt)   # timestamp servers are flaky
}
& $env:SIGNTOOL verify /pa $File | Out-Host
if ($LASTEXITCODE -ne 0) { throw "signtool verify failed for $File" }
Write-Host "Signed $File"
