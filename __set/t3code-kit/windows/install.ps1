# Run in PowerShell as your normal Windows user.
$ErrorActionPreference = 'Stop'
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'Install App Installer (winget) from Microsoft Store first.' }
# Set before first launch; persist for the current Windows user.
[Environment]::SetEnvironmentVariable('T3CODE_TELEMETRY_ENABLED', 'false', 'User')
[Environment]::SetEnvironmentVariable('T3CODE_OTEL_SDK_DISABLED', 'true', 'User')
$env:T3CODE_TELEMETRY_ENABLED = 'false'
$env:T3CODE_OTEL_SDK_DISABLED = 'true'
winget install --id T3Tools.T3Code --exact --source winget --accept-source-agreements --accept-package-agreements
if ($LASTEXITCODE -ne 0) { throw "winget install returned $LASTEXITCODE. If already installed, check winget list --id T3Tools.T3Code --exact." }
Write-Host 'Sign out/in to Windows (or restart Explorer) before launching the app so it inherits the new user environment.'
Write-Host 'Settings > Environments > Add environment > SSH; use your existing SSH alias.'
Write-Host 'Disable Local environment in Settings > Environments. Do not sign in to T3 Connect.'
