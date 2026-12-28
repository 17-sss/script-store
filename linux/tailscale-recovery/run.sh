#!/bin/bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
name=tailscale-recovery
dest=/usr/local/lib/$name
units=/etc/systemd/system
config=settings.ini
usage() {
  cat <<'HELP'
./run.sh init           로컬 settings.ini 생성 (기존 파일 유지)
./run.sh check          로컬 설정으로 한 번 진단, 재시작 없음
sudo ./run.sh on        설정 적용 및 부팅 자동 실행
sudo ./run.sh off       자동 복구 중지 및 부팅 자동 실행 해제
./run.sh status         타이머 상태 확인 (기본)
sudo ./run.sh logs      최근 기록 확인
sudo ./run.sh report    최근 장애 보고서 출력 (JSON)
HELP
}
(( $# <= 1 )) || { usage >&2; exit 2; }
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
  on|off)
    if (( EUID != 0 )); then echo 'sudo로 실행하세요.' >&2; exit 1; fi
    if [[ $1 == off ]]; then
      if [[ -f $units/$name.timer ]]; then
        systemctl disable --now "$name.timer"
        systemctl stop "$name.service"
      fi
      echo '자동 복구 꺼짐. tailscaled는 그대로 유지됩니다.'
      exit
    fi
    python3 -I ./check.py validate "$config"
    if [[ -f $units/$name.timer ]]; then
      systemctl stop "$name.timer" "$name.service"
    fi
    install -d -o root -g root -m 755 "$dest"
    install -o root -g root -m 644 incident.py "$dest/incident.py"
    install -o root -g root -m 644 check.py "$dest/check.py"
    install -o root -g root -m 600 "$config" "$dest/$config"
    for ext in service timer; do
      install -o root -g root -m 644 "$name.$ext" "$units/$name.$ext"
    done
    systemctl daemon-reload
    systemctl enable --now "$name.timer"
    systemctl is-active "$name.timer"
    ;;
  check) exec python3 -I ./check.py check "$config" ;;
  status)
    systemctl show "$name.timer" -p LoadState -p ActiveState -p UnitFileState -p NextElapseUSecMonotonic
    if [[ -f $dest/check.py && ! -f $dest/incident.py ]]; then echo "이전 설치본 사용 중. 보고서 기능 적용은 sudo ./run.sh on"; fi
    if (( EUID == 0 )); then journalctl -q -u "$name.service" -n 12 --no-pager; else echo '기록은 sudo ./run.sh logs 로 확인하세요.'; fi ;;
  report)
    if (( EUID != 0 )); then echo 'sudo ./run.sh report로 실행하세요.' >&2; exit 1; fi
    shopt -s nullglob
    reports=(/var/lib/tailscale-recovery/incidents/[0-9]*.json)
    if (( ${#reports[@]} == 0 )); then echo '저장된 장애 보고서가 없습니다.' >&2; exit 1; fi
    exec cat -- "${reports[-1]}" ;;
  logs) exec journalctl -u "$name.service" -n 80 --no-pager ;;
  help|-h|--help) usage ;;
  *) usage; exit 2 ;;
esac
