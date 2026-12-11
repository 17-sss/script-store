#!/usr/bin/env bash
set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"
command -v curl >/dev/null || { echo 'Install curl first: sudo apt install curl'; exit 1; }
command -v systemctl >/dev/null
command -v loginctl >/dev/null
# Do not overwrite a custom/symlinked home or config.
[[ ! -L $T3_HOME && ! -L $T3_HOME/service.env ]] || { echo 'Symlinked T3 data/config; configure manually.' >&2; exit 1; }
# Stop the old user service before installing/configuring.
if systemctl --user is-active --quiet "$UNIT"; then
  systemctl --user stop "$UNIT"
fi
# Preserve existing unrelated service settings; replace only our five keys.
mkdir -p "$T3_HOME"
umask 077
cfg=$(mktemp "$T3_HOME/.service.env.XXXXXX")
installer=$(mktemp)
trap 'rm -f -- "$cfg" "$installer"' EXIT
if [[ -f $T3_HOME/service.env ]]; then
  awk '!/^[[:space:]]*(T3CODE_HOST|T3CODE_PORT|T3CODE_LAN|T3CODE_TELEMETRY_ENABLED|T3CODE_OTEL_SDK_DISABLED)[[:space:]]*=/' "$T3_HOME/service.env" > "$cfg"
fi
cat >> "$cfg" <<'ENV'
T3CODE_HOST=127.0.0.1
T3CODE_PORT=3773
T3CODE_LAN=false
T3CODE_TELEMETRY_ENABLED=false
T3CODE_OTEL_SDK_DISABLED=true
ENV
mv -- "$cfg" "$T3_HOME/service.env"
# Official standalone stable installer (not dependent on nvm).
# Optionally pin a reviewed version: T3CODE_VERSION=... bash install.sh
curl --proto '=https' --tlsv1.2 -fsSL https://t3.codes/install.sh -o "$installer"
env -u T3CODE_CHANNEL sh "$installer"
[[ -x $HOME/.local/bin/t3 ]] || { echo 'Expected official launcher not found.' >&2; exit 1; }
T3="$HOME/.local/bin/t3"
"$T3" --version
# Use the same user for all agent logins and the service.
sudo loginctl enable-linger "$(id -un)"
# Keep an explicit service PATH for nvm and ~/.local/bin; rerun after node upgrades.
# Only accept simple absolute path components in the generated systemd setting.
service_path="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
for agent in node codex agy; do
  if location=$(command -v "$agent") && [[ $location == /* ]]; then
    dir=$(dirname -- "$location")
    if [[ $dir =~ ^/[a-zA-Z0-9_./+@-]+$ ]]; then service_path="$dir:$service_path"; fi
  else
    echo "Note: $agent not found on the current PATH; install/configure if needed."
  fi
done
[[ $service_path =~ ^[a-zA-Z0-9_./+@:-]+$ ]] || { echo 'Unusual PATH; configure systemd manually.' >&2; exit 1; }
dropin="$HOME/.config/systemd/user/$UNIT.d"
mkdir -p "$dropin"
printf '[Service]\nEnvironment="PATH=%s"\n' "$service_path" > "$dropin/90-t3code-kit-path.conf"
systemctl --user daemon-reload
"$T3" service install
"$T3" service restart
"$T3" service status
systemctl --user is-active "$UNIT"
echo 'Check listener (expected: 127.0.0.1:3773):'
ss -lntp | grep ':3773' || true
printf '\nNext: Desktop > Settings > Environments > Add environment > SSH.\nUse your existing SSH alias. Disable Local environment if desired.\nIf previously linked to T3 Connect, check t3 connect status and unlink/sign out if needed.\n'
