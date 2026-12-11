param([ValidateSet('status','update')][string]$Action = 'status')
$ErrorActionPreference = 'Stop'
if ($Action -eq 'update') {
    # Quit the app and finish active work before upgrading.
    winget upgrade --id T3Tools.T3Code --exact --source winget --accept-source-agreements --accept-package-agreements
    if ($LASTEXITCODE -ne 0) { throw "winget upgrade returned $LASTEXITCODE (possibly no update available)." }
} else {
    winget list --id T3Tools.T3Code --exact
    Write-Host ('Telemetry (User): ' + [Environment]::GetEnvironmentVariable('T3CODE_TELEMETRY_ENABLED','User'))
    Write-Host ('Relay tracing (User): ' + [Environment]::GetEnvironmentVariable('T3CODE_OTEL_SDK_DISABLED','User'))
}
