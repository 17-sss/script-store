#!/bin/bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
name=tailscale-recovery
config=settings.ini
usage() {
  cat <<'HELP'
./run.sh init           로컬 settings.ini 생성 (기존 파일 유지)
./run.sh check          로컬 설정으로 한 번 진단, 재시작 없음
sudo ./run.sh on        설정 적용 및 부팅 자동 실행
sudo ./run.sh off       자동 복구 중지 및 부팅 자동 실행 해제
./run.sh status         타이머와 설치 상태 확인 (기본)
sudo ./run.sh status    최근 검사와 복구 잠금 확인
sudo ./run.sh logs      최근 기록 확인
sudo ./run.sh reports     장애 보고서 목록
sudo ./run.sh report [ID] 최근 또는 지정한 장애 보고서 (JSON)
sudo ./run.sh summary     누적 장애 및 복구 통계
HELP
}
(( $# <= 1 )) || [[ $# == 2 && $1 == report && $2 =~ ^[0-9]{1,18}$ ]] || { usage >&2; exit 2; }
case ${1:-status} in
  init)
    umask 077
    set -C
    cat settings.ini.example > "$config"
    echo 'settings.ini의 peers에 감시할 상대 IPv4 주소를 입력하세요.'
    exit ;;
  on|check)
    if [[ ! -f $config || -L $config ]]; then
      echo './run.sh init 후 settings.ini를 설정하세요.' >&2
      exit 2
    fi ;;
esac
case ${1:-status} in
  on|off|status|report|reports|summary)
    exec python3 -IB ./manage.py "${1:-status}" "${@:2}" ;;
  check) exec python3 -IB ./check.py check "$config" ;;
  logs) exec journalctl -u "$name.service" -n 80 --no-pager ;;
  help|-h|--help) usage ;;
  *) usage; exit 2 ;;
esac
