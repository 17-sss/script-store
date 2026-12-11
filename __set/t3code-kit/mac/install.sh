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
