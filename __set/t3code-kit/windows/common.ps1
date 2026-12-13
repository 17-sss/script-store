# Shared by the Windows entry points. Keep this file ASCII for Windows PowerShell 5.1.
$ErrorActionPreference = 'Stop'
# Handle WinGet's documented no-match exit code even in PS7 sessions with native errors enabled.
if (Test-Path Variable:PSNativeCommandUseErrorActionPreference) { $PSNativeCommandUseErrorActionPreference = $false }
$policyPath = 'C:\Program Files\T3Code\policy.json'
$policyKey = 'HKLM:\SOFTWARE\Policies\T3Tools\T3Code'
$privacyVariables = @{ T3CODE_TELEMETRY_ENABLED = 'false'; T3CODE_OTEL_SDK_DISABLED = 'true' }
$packageArgs = @('--id','T3Tools.T3Code','--exact','--source','winget','--scope','user','--accept-source-agreements','--disable-interactivity')
$kitVersion = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../VERSION')).Trim()
if ($kitVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') { throw 'Invalid kit VERSION file.' }
function Assert-T3Host([switch]$PolicySetup) {
    if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitProcess) {
        throw 'Use 64-bit PowerShell on Windows.'
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $admin = ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($admin -and -not $PolicySetup) { throw 'Use a non-elevated PowerShell as the Desktop user.' }
}
function Assert-T3Closed {
    if (Get-Process -Name 'T3 Code','T3 Code (Alpha)','T3 Code (Beta)','T3 Code (Nightly)','t3' -ErrorAction SilentlyContinue) {
        throw 'Save your work and quit all T3 Code desktops and standalone t3 processes first.'
    }
}
function Assert-T3Path([string]$Path) {
    # Inspect parents first, including an existing junction leading into another tree.
    $parent = [IO.Path]::GetDirectoryName($Path)
    if ($parent) { Assert-T3Path $parent }
    try { $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop }
    catch [System.Management.Automation.ItemNotFoundException] { return }
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point at $Path. Review manually." }
}
function Assert-T3ProfileOutsidePurge([string]$Path,[string[]]$PurgePaths) {
    if (-not [IO.Path]::IsPathRooted($Path) -or $Path -match '^[A-Za-z]:[^\\/]') {
        throw 'A protected profile uses a relative path. Review it before purging.'
    }
    $separator = [IO.Path]::DirectorySeparatorChar
    $absolute = [IO.Path]::GetFullPath($Path).TrimEnd($separator)
    if (-not $absolute -or $absolute -match '^[A-Za-z]:$') { throw 'Protected profile points to the filesystem root.' }
    Assert-T3Path $absolute
    foreach ($candidate in $PurgePaths) {
        if ($absolute -eq $candidate -or $absolute.StartsWith($candidate + $separator, [StringComparison]::OrdinalIgnoreCase) -or
            $candidate.StartsWith($absolute + $separator, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Purge overlaps independent SSH/provider data at $candidate."
        }
    }
    if (-not (Test-Path -LiteralPath $absolute -PathType Container)) { return }
    # Windows PowerShell 5.1 cannot resolve every reparse tag. Walk ordinary directories
    # explicitly, including hidden entries, and stop before following any redirected child.
    $pending = [Collections.Generic.Stack[IO.DirectoryInfo]]::new()
    $pending.Push([IO.DirectoryInfo]::new($absolute))
    while ($pending.Count -gt 0) {
        $directory = $pending.Pop()
        foreach ($entry in $directory.EnumerateFileSystemInfos()) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Reparse point inside protected profile $absolute. Review manually before purging."
            }
            if ($entry -is [IO.DirectoryInfo]) { $pending.Push($entry) }
        }
    }
}
function Assert-T3Policy {
    Assert-T3Path $policyPath
    $file = Test-Path -LiteralPath $policyPath
    if (Test-Path -LiteralPath $policyKey) {
        if ($file) { throw 'Both file and registry policies exist. Ask the administrator to resolve this.' }
        $key = Get-Item -LiteralPath $policyKey
        if ($key.GetValueNames() -contains 'Policy') {
            if ($key.GetValueNames().Count -ne 1 -or $key.SubKeyCount -or $key.GetValueKind('Policy') -ne 'String') {
                throw 'Mixed or unsupported registry policy. Ask the administrator to review it.'
            }
            $json = $key.GetValue('Policy')
        } else {
            if ($key.GetValue('Connect') -ne 0 -or $key.GetValue('Telemetry') -ne 0 -or
                -not $key.GetValue('Organization')) {
                throw 'Ask your administrator to enforce Connect off and telemetry off.'
            }
            return
        }
    } elseif ($file) {
        $json = [IO.File]::ReadAllText($policyPath)
    } else {
        throw 'Machine policy missing. Run manage.ps1 policy from elevated PowerShell once.'
    }
    try { $doc = $json | ConvertFrom-Json -ErrorAction Stop } catch { throw 'Invalid machine policy JSON. Contact its owner.' }
    if ($doc.schemaVersion -ne 1 -or -not $doc.organization -or
        $doc.limits.telemetry -isnot [bool] -or $doc.limits.telemetry -or
        $doc.limits.connect -isnot [bool] -or $doc.limits.connect) {
        throw 'The existing policy does not enforce telemetry and Connect off. Contact its owner.'
    }
}
function Test-T3Privacy {
    foreach ($name in $privacyVariables.Keys) {
        foreach ($scope in 'User','Process') {
            if ([Environment]::GetEnvironmentVariable($name,$scope) -cne $privacyVariables[$name]) { return $false }
        }
    }
    return $true
}
function Get-T3Exe {
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    return (Join-Path $local 'Programs\t3code\T3 Code (Beta).exe')
}
function Get-T3Home {
    $base = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.t3'
    foreach ($scope in 'User','Process','Machine') {
        $configured = [Environment]::GetEnvironmentVariable('T3CODE_HOME',$scope)
        if ($configured -and $configured -ne $base) { throw 'Custom T3CODE_HOME in use. Review this installation manually.' }
    }
    return $base
}
function Test-T3Package {
    # This probe needs only the exit code. Keep localized tables out of the PS 5.1 pipeline.
    & winget.exe list @packageArgs > $null
    if ($LASTEXITCODE -eq 0) { return $true }
    if ($LASTEXITCODE -eq -1978335212) { return $false } # 0x8A150014 NO_APPLICATIONS_FOUND
    throw "winget list failed ($LASTEXITCODE)."
}
function Get-T3Version {
    $exe = Get-T3Exe
    Assert-T3Path $exe
    if (-not [IO.File]::Exists($exe)) { throw "Desktop executable missing at $exe. Review the installation." }
    $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).ProductVersion
    if ($version -notmatch '^(\d+\.\d+\.\d+)(?:\.0)?(?:\+.*)?$') { throw 'Unrecognized stable Desktop product version.' }
    return $Matches[1]
}
function Assert-T3ClientConfig {
    $settings = Join-Path (Get-T3Home) 'userdata\desktop-settings.json'
    Assert-T3Path $settings
    try { $prefs = [IO.File]::ReadAllText($settings) | ConvertFrom-Json -ErrorAction Stop }
    catch { throw 'Missing or invalid desktop-settings.json. Review it before opening Desktop.' }
    if ($prefs.localEnvironmentEnabled -isnot [bool] -or $prefs.localEnvironmentEnabled) {
        throw "Close Desktop and set localEnvironmentEnabled to false in $settings. Other settings are preserved."
    }
}
function Assert-T3Signature {
    $signature = Get-AuthenticodeSignature -LiteralPath (Get-T3Exe)
    if ($signature.Status -ne 'Valid') { throw "Desktop Authenticode verification: $($signature.Status)" }
    Write-Output "Desktop Authenticode: Valid ($($signature.SignerCertificate.Subject))"
}
function Invoke-T3DesktopInstall([string]$Version) {
    if ($Version -ne $kitVersion) { throw "This kit requires Desktop $kitVersion." }
    Assert-T3Closed
    Assert-T3Policy
    if (-not (Test-T3Privacy)) { throw 'Run install.ps1 and follow its sign-in instructions first.' }
    Assert-T3ClientConfig
    Assert-T3Path (Get-T3Exe)
    $operation = 'install'
    if (Test-T3Package) {
        $current = Get-T3Version
        if ($current -eq $Version) { Assert-T3Signature; Write-Output "Desktop $current already installed."; return }
        if ([version]$current -gt [version]$Version) { throw "Desktop $current is newer. Use a matching kit on all machines." }
        $operation = 'upgrade'
    }
    & winget.exe $operation @packageArgs --version $Version --silent --accept-package-agreements
    if ($LASTEXITCODE -ne 0) { throw "winget $operation failed ($LASTEXITCODE)." }
    if (-not (Test-T3Package) -or (Get-T3Version) -ne $Version) { throw 'Installed package/version verification failed.' }
    Assert-T3Policy
    if (-not (Test-T3Privacy)) { throw 'Post-install privacy check failed.' }
    Assert-T3Signature
}
