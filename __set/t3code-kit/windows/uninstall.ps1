param([switch]$Purge)
$ErrorActionPreference = 'Stop'
if ($Purge) {
    Write-Warning 'Deletes local T3 Code threads, worktrees, managed credentials, connections and caches. Back up first.'
    if ((Read-Host 'Type DELETE to continue') -cne 'DELETE') { throw 'Cancelled' }
}
# Quit T3 Code first; stop only recognized Desktop processes, not all node.exe processes.
$names = @('T3 Code','T3 Code (Alpha)','T3 Code (Beta)','T3 Code (Nightly)','t3code','t3-code-desktop')
Get-Process -Name $names -ErrorAction SilentlyContinue | Stop-Process -Force
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'winget missing; uninstall Desktop in Settings > Apps first.' }
winget list --id T3Tools.T3Code --exact --accept-source-agreements
if ($LASTEXITCODE -eq 0) {
    winget uninstall --id T3Tools.T3Code --exact
    if ($LASTEXITCODE -ne 0) { throw "winget uninstall returned $LASTEXITCODE" }
} else {
    Write-Warning 'Package not found by winget or lookup failed. Check Settings > Apps for manual/nightly installs before purging.'
    if ((Read-Host 'Confirm Desktop is uninstalled (YES)') -cne 'YES') { throw 'Cancelled' }
}
if ($Purge) {
    # Known per-user paths only. Do not remove reparse points or follow them.
    function Remove-T3Tree([string]$Path) {
        if (-not (Test-Path -LiteralPath $Path)) { return }
        $item = Get-Item -LiteralPath $Path -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            Write-Warning "Skipping reparse point: $Path"; return
        }
        if ($item.PSIsContainer) {
            Get-ChildItem -LiteralPath $Path -Force | ForEach-Object { Remove-T3Tree $_.FullName }
            if (@(Get-ChildItem -LiteralPath $Path -Force).Count -eq 0) { Remove-Item -LiteralPath $Path -Force }
        } else { Remove-Item -LiteralPath $Path -Force }
    }
    $paths = @(
        "$HOME\.t3", "$env:APPDATA\t3code", "$env:APPDATA\t3code-v2",
        "$env:APPDATA\T3 Code (Alpha)", "$env:APPDATA\T3 Code (Beta)", "$env:APPDATA\T3 Code (Nightly)",
        "$env:LOCALAPPDATA\t3code-updater", "$env:LOCALAPPDATA\t3-code-desktop-updater"
    )
    foreach ($path in $paths) { Remove-T3Tree $path }
}
# Leave telemetry opt-outs in place for a safer future reinstall.
Write-Host 'Check for leftovers (Desktop-only client expected):'
Get-Process -Name $names -ErrorAction SilentlyContinue
Get-Command t3 -ErrorAction SilentlyContinue
Write-Host 'Standalone CLI, scheduled tasks, WSL installs, other channels: uninstall separately if used.'
