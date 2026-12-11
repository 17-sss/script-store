#!/usr/bin/env bash
set -euo pipefail
[[ $(uname -s) == Darwin && $EUID -ne 0 ]] || { echo 'Run on macOS as your normal user.'; exit 1; }
case "${1:-status}" in
  status) brew list --cask --versions t3-code; cat '/Library/Application Support/T3Code/policy.json' ;;
  update) brew upgrade --cask t3-code ;;
  *) echo 'Usage: bash manage.sh {status|update}'; exit 2 ;;
esac
