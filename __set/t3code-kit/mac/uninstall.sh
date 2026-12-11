#!/usr/bin/env bash
set -euo pipefail
[[ $(uname -s) == Darwin && $EUID -ne 0 ]] || { echo 'Run on macOS as your normal user.'; exit 1; }
case "${1:-}" in ''|--purge) ;; *) echo 'Usage: bash uninstall.sh [--purge]'; exit 2;; esac
if [[ ${1:-} == --purge ]]; then
  echo 'WARNING: removes T3 Code threads, worktrees, managed credentials, local connections and cache. Back up first.'
  read -r -p 'Type DELETE to continue: ' answer
  [[ $answer == DELETE ]] || exit 1
fi
# Quit via Cmd+Q first. Only target the known T3 Code process names.
for name in 'T3 Code' 'T3 Code (Beta)' 'T3 Code (Alpha)' 'T3 Code (Nightly)' t3code; do
  pkill -TERM -u "$(id -u)" -x "$name" 2>/dev/null || true
done
if command -v brew >/dev/null && brew list --cask t3-code >/dev/null 2>&1; then
  brew uninstall --cask t3-code
fi
# A manually installed .app is not owned by Homebrew; remove it in Finder.
POLICY='/Library/Application Support/T3Code/policy.json'
CONTENT='{"schemaVersion":1,"organization":"Local T3 Code privacy kit","limits":{"telemetry":false,"connect":false}}'
if [[ -f $POLICY && ! -L $POLICY && $(cat "$POLICY") == "$CONTENT" ]]; then sudo rm -- "$POLICY"; fi
if [[ ${1:-} == --purge ]]; then
  for path in "$HOME/.t3" "$HOME/Library/Application Support/t3code" "$HOME/Library/Application Support/t3code-v2" "$HOME/Library/Application Support/T3 Code (Alpha)" "$HOME/Library/Application Support/T3 Code (Beta)" "$HOME/Library/Application Support/T3 Code (Nightly)" "$HOME/Library/Caches/t3code" "$HOME/Library/Caches/com.t3tools.t3code"; do
    [[ ! -L $path ]] || { echo "Skipping symlink: $path"; continue; }
    rm -rf -- "$path"
  done
fi
echo 'If installed manually, remove T3 Code.app from Applications. This script is for the Desktop-only client.'
