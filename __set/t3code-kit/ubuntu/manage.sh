#!/usr/bin/env bash
set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"
case "${1:-status}" in
  status) require_t3; t3 service status; systemctl --user status "$UNIT" --no-pager ;;
  start|stop) systemctl --user "$1" "$UNIT" ;;
  restart) require_t3; t3 service restart ;;
  logs) journalctl --user -u "$UNIT" -n 100 -f ;;
  update) require_t3; t3 update --yes; t3 service status ;;
  check) require_t3; t3 --version; loginctl show-user "$(id -un)" -p Linger; systemctl --user show "$UNIT" -p EnvironmentFiles -p FragmentPath; ss -lntp | grep ':3773' || true; t3 connect status ;;
  *) echo 'Usage: bash manage.sh {status|start|stop|restart|logs|update|check}'; exit 2 ;;
esac
