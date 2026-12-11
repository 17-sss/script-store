#!/usr/bin/env bash
set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"
case "${1:-}" in ''|--purge) ;; *) echo 'Usage: bash uninstall.sh [--purge]'; exit 2;; esac
if [[ ${1:-} == --purge ]]; then
  echo "WARNING: deletes $T3_HOME, including threads, managed credentials and worktrees. Back up/commit first."
  read -r -p 'Type DELETE to continue: ' answer
  [[ $answer == DELETE ]] || exit 1
fi
# Disconnect all Desktop clients first so they cannot automatically reinstall the runtime.
if command -v t3 >/dev/null; then
  t3 service uninstall
  t3 uninstall
else
  systemctl --user disable --now "$UNIT" 2>/dev/null || true
fi
# Fallback for earlier npm installation (current active nvm version only).
if command -v npm >/dev/null && [[ -d $(npm root -g)/t3 ]]; then npm uninstall -g t3; fi
systemctl --user disable --now "$UNIT" 2>/dev/null || true
rm -f -- "$HOME/.local/bin/t3" "$HOME/.config/systemd/user/$UNIT" \
  "$HOME/.config/systemd/user/$UNIT.d/90-t3code-kit-path.conf"
rmdir "$HOME/.config/systemd/user/$UNIT.d" 2>/dev/null || true
systemctl --user daemon-reload
if [[ ${1:-} == --purge ]]; then
  [[ ! -L $T3_HOME ]] || { echo 'Refusing to purge symlinked T3 home.' >&2; exit 1; }
  rm -rf -- "$T3_HOME"
fi
# Linger stays enabled: other user services may rely on it.
echo 'Remaining launcher/processes (if any):'
command -v t3 || true
systemctl --user list-unit-files | grep -F "$UNIT" || true
pgrep -a -u "$(id -u)" -f '(^|/)(t3code|t3)( |$)|/\.t3/runtime/' || true
