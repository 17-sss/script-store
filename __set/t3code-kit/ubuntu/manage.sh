#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
[[ $# -le 1 ]] || fail 'manage.sh [start|stop|restart|status|logs|check|update]'
case ${1:-status} in
  check) login_privacy_ready "$(account_login_shell)" || fail 'SSH 로그인 셸의 개인정보 설정을 확인하세요.'; require_t3; service_check; mobile_if_managed check ;;
  status) require_t3; check_unit; "$T3" service status ;;
  logs) check_unit; journalctl --user -u "$UNIT" _COMM=systemd -n 100 -f ;;
  stop) lock_changes; check_unit; mobile_if_managed disable; systemctl --user stop "$UNIT" ;;
  start|restart)
    lock_changes; require_t3; check_unit; check_policy; no_other_server
    grep -Fxq "ExecStart=$T3 __service-launcher" "$FRAGMENT" || fail "설치된 서비스 버전을 확인하세요."
    # The launcher can select a different child version after an in-app update.
    /usr/bin/python3 -I - "$T3_HOME/runtime/service-state.json" "$VERSION" <<'PYCODE'
import json, sys
with open(sys.argv[1]) as f:
    state = json.load(f)
if state.get("activeVersion") != sys.argv[2] or state.get("update"):
    sys.exit("검증 버전과 서비스 선택 버전이 다르거나 업데이트 중입니다.")
PYCODE
    # Never start if the privacy configuration has drifted.
    render_env --check
    mobile_if_managed check
    systemctl --user "$1" "$UNIT"
    if ! (wait_for_service); then systemctl --user stop "$UNIT"; exit 1; fi
    ;;
  update) exec bash "$(dirname -- "${BASH_SOURCE[0]}")/install.sh" ;;
  *) echo 'manage.sh [start|stop|restart|status|logs|check|update]' >&2; exit 2 ;;
esac
