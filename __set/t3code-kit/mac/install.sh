#!/usr/bin/env bash
set -euo pipefail
[[ $(uname -s) == Darwin && $EUID -ne 0 ]] || { echo 'Run on macOS as your normal user.'; exit 1; }
# Use the official managed policy path so Finder/Dock launches also opt out.
# This is machine-wide; never overwrite another administrator's policy.
POLICY='/Library/Application Support/T3Code/policy.json'
CONTENT='{"schemaVersion":1,"organization":"Local T3 Code privacy kit","limits":{"telemetry":false,"connect":false}}'
command -v brew >/dev/null || { echo 'Install Homebrew first: https://brew.sh'; exit 1; }
if [[ -e $POLICY || -L $POLICY ]]; then
  [[ ! -L $POLICY && $(cat "$POLICY") == "$CONTENT" ]] || { echo "Existing policy: $POLICY; ask administrator to merge settings."; exit 1; }
else
  # On managed Macs, check with IT first: native MDM policy and file cannot coexist.
  sudo mkdir -p "$(dirname "$POLICY")"
  printf '%s\n' "$CONTENT" | sudo tee "$POLICY" >/dev/null
  sudo chmod 644 "$POLICY"
fi
export T3CODE_TELEMETRY_ENABLED=false T3CODE_OTEL_SDK_DISABLED=true
if brew list --cask t3-code >/dev/null 2>&1; then
  echo 'T3 Code already installed. Use brew upgrade --cask t3-code to update.'
else
  brew install --cask t3-code
fi
echo 'Quit/reopen T3 Code. Settings > Environments > Add environment > SSH; use existing alias.'
echo 'Disable Local environment in Settings > Environments for remote-only use.'
