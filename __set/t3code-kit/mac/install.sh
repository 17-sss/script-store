#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
mac_user
[[ $# == 0 ]] || fail 'Usage: bash install.sh'
brew_ready
command -v ssh >/dev/null || fail 'OpenSSH 클라이언트가 필요합니다.'
stopped
default_home
# Detect existing settings conflicts before installing a machine-wide policy.
safe_path "$settings"
if [[ -e $settings ]]; then check_local; fi
safe_path "$agent"
if [[ -e $agent ]]; then
  [[ -f $agent ]] || fail "LaunchAgent 경로가 일반 파일이 아닙니다: $agent"
  agent_contents | cmp -s - "$agent" || fail "기존 LaunchAgent를 보존합니다: $agent"
fi
if [[ -e $app ]] && ! cask_installed; then fail "수동 설치된 앱을 보존합니다: $app"; fi
install_policy
install_agent
prepare_local
if ! cask_installed; then brew install --cask --appdir=/Applications homebrew/cask/t3-code; fi
check_app
check_policy
check_agent
check_local
echo 'Desktop: Settings > Environments > Add environment > SSH (Ubuntu SSH 별칭)'
