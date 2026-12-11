#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
mac_user
[[ $# -le 1 ]] || fail 'Usage: bash manage.sh {start|status|check|logs|update}'
case ${1:-status} in
  logs) printf 'Desktop 로그 폴더: %s\n' "$HOME/.t3/userdata/logs" ;;
  status)
    if [[ -d $app ]]; then version=$(app_version); echo "Desktop $version"; else echo 'Desktop 미설치 (기본 경로)'; fi
    if desktop_running; then echo 'Desktop 실행 중'; else echo 'Desktop 종료됨'; fi ;;
  check|start|update)
    brew_ready
    check_policy
    check_agent
    check_local
    command -v ssh >/dev/null || fail 'OpenSSH 클라이언트를 찾지 못했습니다.'
    case ${1:-status} in
      update)
        stopped
        cask_installed || fail '설치 후 업데이트하세요.'
        brew upgrade --cask --greedy --appdir=/Applications homebrew/cask/t3-code
        check_app; check_policy; check_agent; check_local ;;
      start) check_app; T3CODE_OTEL_SDK_DISABLED=true open -a "$app" ;;
      *)
        check_app
        echo 'Desktop 정책, GUI OTLP 비활성화, 원격 전용 설정 및 SSH 확인 완료' ;;
    esac ;;
  *) fail 'Usage: bash manage.sh {start|status|check|logs|update}' ;;
esac
