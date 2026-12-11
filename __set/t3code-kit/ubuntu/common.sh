#!/usr/bin/env bash
# Shared helpers (source, do not execute directly).
set -euo pipefail
[[ $(uname -s) == Linux && $EUID -ne 0 ]] || { echo 'Run on the Ubuntu VM as your normal user, not root.' >&2; exit 1; }
export PATH="$HOME/.local/bin:$PATH"
T3_HOME="$HOME/.t3"
UNIT=t3code.service
# Deliberately limit this kit to the default T3 home to avoid deleting a custom path.
[[ -z ${T3CODE_HOME:-} || $T3CODE_HOME == "$T3_HOME" ]] || { echo 'Custom T3CODE_HOME detected; handle it manually.' >&2; exit 1; }
export T3CODE_HOME="$T3_HOME"
export T3CODE_TELEMETRY_ENABLED=false T3CODE_OTEL_SDK_DISABLED=true
require_t3() { command -v t3 >/dev/null || { echo 'Run install.sh first.' >&2; exit 1; }; }
