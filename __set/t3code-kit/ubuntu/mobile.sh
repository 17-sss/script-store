#!/usr/bin/env bash
set +x
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
[[ $# == 1 ]] || fail 'mobile.sh {enable|pair|status|disable}'
case $1 in
  enable|pair)
    lock_changes
    require_t3
    service_check
    mobile "$1" ;;
  status)
    mobile status
    require_t3
    service_check ;;
  disable)
    lock_changes
    mobile disable ;;
  *) fail 'mobile.sh {enable|pair|status|disable}' ;;
esac
