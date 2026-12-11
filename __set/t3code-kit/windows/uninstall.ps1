#Requires -Version 5.1
param([switch]$Purge)
. "$PSScriptRoot\common.ps1"
Assert-T3Host
Assert-T3Closed
Assert-T3Path (Get-T3Exe)

# Recheck trees before deletion. Delete directories non-recursively so new children fail closed.
function Invoke-T3DataPurge([string]$Path,[switch]$Apply) {
    Assert-T3Path $Path
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Name -in '.git','worktrees' -or ($item.PSIsContainer -and
        [IO.File]::Exists((Join-Path $Path 'HEAD')) -and
        [IO.Directory]::Exists((Join-Path $Path 'objects')))) {
        throw "Git data found at $Path. Back it up and review manually."
    }
    if ($item.PSIsContainer) {
        foreach ($child in Get-ChildItem -LiteralPath $Path -Force) {
            Invoke-T3DataPurge $child.FullName -Apply:$Apply
        }
        if ($Apply) { [IO.Directory]::Delete($Path,$false) }
    } elseif ($Apply) {
        [IO.File]::Delete($Path)
    }
}

$taskName = "t3code-$env:USERDOMAIN-$env:USERNAME"
$task = Get-ScheduledTask -ErrorAction Stop | Where-Object TaskName -EQ $taskName
if ($task) { Write-Warning "Standalone scheduled task present: $taskName" }
$paths = @()
if ($Purge) {
    $base = Get-T3Home
    $roaming = [Environment]::GetFolderPath('ApplicationData')
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    $paths = @(
        (Join-Path $roaming 't3code-v2'), (Join-Path $local 't3code-updater'),
        (Join-Path $base 'userdata'), (Join-Path $base 'caches')
    )
    $profileDir = [Environment]::GetFolderPath('UserProfile')
    $protected = @((Join-Path $profileDir '.ssh'), (Join-Path $profileDir '.codex'),
        (Join-Path $profileDir '.gemini'), $env:CODEX_HOME, $env:GEMINI_HOME)
    foreach ($dir in $protected) {
        if (-not $dir) { continue }
        # With an indirect profile, automatic removal cannot establish ownership.
        $absolute = [IO.Path]::GetFullPath($dir).TrimEnd([IO.Path]::DirectorySeparatorChar)
        Assert-T3Path $absolute
        foreach ($path in $paths) {
            $separator = [IO.Path]::DirectorySeparatorChar
            if ($absolute -eq $path -or $absolute.StartsWith($path + $separator, [StringComparison]::OrdinalIgnoreCase) -or
                $path.StartsWith($absolute + $separator, [StringComparison]::OrdinalIgnoreCase)) {
                throw "Purge overlaps independent SSH/provider data at $path."
            }
        }
    }
    if ($task) {
        throw 'A T3 scheduled task exists. Review/remove the standalone service before purging shared data.'
    }
    Write-Output 'Purge candidates (local conversation history, encrypted credentials, settings, caches, logs):'
    foreach ($path in $paths) { Write-Output $path; Invoke-T3DataPurge $path }
    Write-Output "Preserving all other paths including $base\worktrees and $base\workflows. Back up any needed data."
    if ((Read-Host 'Type DELETE to uninstall Desktop and purge these paths') -cne 'DELETE') { throw 'Cancelled.' }
}
if (Test-T3Package) {
    & winget.exe uninstall @packageArgs --silent
    if ($LASTEXITCODE -ne 0) { throw "winget uninstall failed ($LASTEXITCODE)." }
    if (Test-T3Package) { throw 'Desktop still appears in winget.' }
}
if (Test-Path -LiteralPath (Get-T3Exe)) { throw 'Desktop binary still present. Check installed apps before purging.' }
if ($Purge) {
    Assert-T3Closed
    foreach ($path in $paths) { Invoke-T3DataPurge $path }
    foreach ($path in $paths) { Invoke-T3DataPurge $path -Apply }
}
$shim = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.t3\bin\t3.cmd'
if (Test-Path -LiteralPath $shim) { Write-Output "Remaining Desktop CLI shim: $shim" }
foreach ($cli in Get-Command t3 -CommandType Application -All -ErrorAction SilentlyContinue) {
    Write-Output "Remaining t3 command: $($cli.Source)"
}
Write-Output 'Machine policy and user opt-outs retained. Review remaining .t3/bin/t3.cmd, legacy profiles and other channels separately.'
Write-Output 'Remove/disconnect the SSH environment in all Desktops before removing its Ubuntu runtime.'
