#Requires -Version 5.1
# On Windows, creating the file symlink requires Developer Mode or symlink privileges.
. (Join-Path $PSScriptRoot '../windows/common.ps1')
$root = Join-Path ([IO.Path]::GetTempPath()) ('t3-profile-test-' + [guid]::NewGuid())
$provider = Join-Path $root '.codex'
$userdata = Join-Path $root '.t3/userdata'
$secret = Join-Path $userdata 'credential'
$config = Join-Path $provider 'config'
$fileLink = Join-Path $provider 'auth.json'
$directoryLink = Join-Path $config 'accounts'
function Assert-T3Refusal {
    try { Assert-T3ProfileOutsidePurge $provider @($userdata) }
    catch {
        if ($_.Exception.Message -notlike 'Reparse point inside protected profile *') { throw }
        if ([IO.File]::ReadAllText($secret) -cne 'fixture') { throw 'Lost test credential.' }
        return
    }
    throw 'Protected profile redirect was accepted.'
}
try {
    [IO.Directory]::CreateDirectory($config) | Out-Null
    [IO.Directory]::CreateDirectory($userdata) | Out-Null
    [IO.File]::WriteAllText($secret,'fixture')
    Assert-T3ProfileOutsidePurge $provider @($userdata)
    New-Item -ItemType SymbolicLink -Path $fileLink -Value $secret -ErrorAction Stop | Out-Null
    Assert-T3Refusal
    [IO.File]::Delete($fileLink)
    $linkType = if ($env:OS -eq 'Windows_NT') { 'Junction' } else { 'SymbolicLink' }
    New-Item -ItemType $linkType -Path $directoryLink -Value $userdata -ErrorAction Stop | Out-Null
    Assert-T3Refusal
    Write-Output 'PASS: protected file link and nested directory redirect both prevent purge.'
} finally {
    # Remove link entries first; all cleanup uses fixed fixture paths.
    if ([IO.Directory]::Exists($directoryLink)) { [IO.Directory]::Delete($directoryLink,$false) }
    [IO.File]::Delete($fileLink)
    [IO.File]::Delete($secret)
    foreach ($path in $config,$provider,$userdata,([IO.Path]::GetDirectoryName($userdata)),$root) {
        if ([IO.Directory]::Exists($path)) { [IO.Directory]::Delete($path,$false) }
    }
}
