#Requires -Version 5.1
param(
    [ValidateSet('status','check','logs','update','policy')][string]$Action = 'status',
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version
)
. "$PSScriptRoot\common.ps1"
if ($Version -and $Version -ne $kitVersion) { throw "This kit requires Desktop $kitVersion." }
$Version = $kitVersion
Assert-T3Host -PolicySetup:($Action -eq 'policy')
if ($Action -eq 'policy') {
    Assert-T3Path $policyPath
    if (-not (Test-Path -LiteralPath $policyPath) -and -not (Test-Path -LiteralPath $policyKey)) {
        $json = '{"schemaVersion":1,"organization":"t3code-kit","limits":{"connect":false,"telemetry":false,"updates":{"mode":"off"}}}'
        $dir = [IO.Path]::GetDirectoryName($policyPath)
        [IO.Directory]::CreateDirectory($dir) | Out-Null
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        $stream = [IO.File]::Open($policyPath,'CreateNew','Write','None')
        try { $stream.Write($bytes,0,$bytes.Length) } finally { $stream.Dispose() }
    }
    Assert-T3Policy
    Write-Output 'Machine policy is ready. Continue as the normal Desktop user.'
    return
}
if ($Action -eq 'logs') {
    $dir = Join-Path (Get-T3Home) 'userdata\logs'
    Assert-T3Path $dir
    if (Test-Path -LiteralPath $dir) { Get-ChildItem -LiteralPath $dir -File | Select-Object Name,LastWriteTime,Length }
    return
}
if ($Action -eq 'update') {
    if (-not (Test-T3Package)) { throw 'Install Desktop with install.ps1 first.' }
    Invoke-T3DesktopInstall $Version
    return
}
$installed = Test-T3Package
$privacy = Test-T3Privacy
Write-Output "T3 Code privacy variables (user + shell) configured: $privacy"
if ($installed) { Write-Output "Desktop executable version: $(Get-T3Version)" }
Assert-T3Policy
Write-Output 'Managed policy: telemetry off, Connect off.'
if ($Action -eq 'check') {
    Get-Command ssh.exe -CommandType Application -ErrorAction Stop | Out-Null
    if (-not $installed -or -not $privacy) { throw 'Client check failed. Run install.ps1.' }
    if ((Get-T3Version) -ne $kitVersion) { throw "Desktop must match kit version $kitVersion." }
    Assert-T3ClientConfig
    Assert-T3Signature
}
