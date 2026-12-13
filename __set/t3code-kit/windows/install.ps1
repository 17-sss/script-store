#Requires -Version 5.1
param([ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version)
. "$PSScriptRoot\common.ps1"
if ($Version -and $Version -ne $kitVersion) { throw "This kit requires Desktop $kitVersion." }
$Version = $kitVersion
Assert-T3Host
Assert-T3Closed
Assert-T3Policy
Get-Command winget.exe,ssh.exe -CommandType Application -ErrorAction Stop | Out-Null
foreach ($name in $privacyVariables.Keys) {
    if ([Environment]::GetEnvironmentVariable($name,'User') -cne $privacyVariables[$name]) {
        [Environment]::SetEnvironmentVariable($name,$privacyVariables[$name],'User')
    }
}
if (-not (Test-T3Privacy)) {
    throw 'User privacy settings saved. Sign out of Windows, sign back in, and rerun this script before opening Desktop.'
}
$settings = Join-Path (Get-T3Home) 'userdata\desktop-settings.json'
Assert-T3Path $settings
if (-not (Test-Path -LiteralPath $settings)) {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($settings)) | Out-Null
    $bytes = [Text.Encoding]::UTF8.GetBytes('{"localEnvironmentEnabled":false}')
    $stream = [IO.File]::Open($settings,'CreateNew','Write','None')
    try { $stream.Write($bytes,0,$bytes.Length) } finally { $stream.Dispose() }
}
Invoke-T3DesktopInstall $Version
Write-Output 'Desktop: Settings > Environments > Add environment > SSH. Select your Ubuntu SSH alias.'
