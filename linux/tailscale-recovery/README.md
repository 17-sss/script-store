# Tailscale 자동 복구

Linux에서 SSH 세션이 멈췄을 때 상대 장비의 TSMP 응답을 확인하고, 장애가 이어지면 실행 중인 `tailscaled`를 재시작합니다. 재시작하는 동안 이 장비의 모든 Tailscale 연결이 잠시 끊길 수 있습니다.

systemd, Bash, Python 3.8 이상(`/usr/bin/python3`), iproute2의 `ss`, Tailscale CLI가 필요합니다. IPv4 SSH 연결을 지원합니다.

## 설정

저장소 루트에서 실행합니다. 기존 설정이 있으면 `init`을 건너뛰세요.

```bash
cd linux/tailscale-recovery
./run.sh init
```

[settings.ini.example](settings.ini.example)을 복사해 만든 `settings.ini`는 Git에서 제외됩니다. 예시 파일에는 실제 주소를 넣지 마세요.

| [monitor] 항목 | 설정 방법 |
|---|---|
| peers | 이 장비에 접속하는 상대 장비의 Tailscale IPv4 주소 1~4개를 쉼표로 구분합니다. 기본값은 비어 있습니다. |
| ssh_port | 이 장비에서 SSH를 받는 포트입니다. 기본값은 22입니다. |
| failures | 1분 간격으로 몇 회 연속 실패하면 재시작할지 정합니다. 기본값은 3, 최솟값은 2입니다. |
| cooldown_minutes | 재시작 후 다시 시도하기까지 기다릴 시간입니다. 기본값은 30분, 최솟값은 1분입니다. |

기존 `primary.local`을 쓰던 장비는 그 주소와 기존 보조 주소를 `peers`에 옮기세요. 이전 설치본은 `on`을 다시 실행하기 전까지 기존 설정을 사용합니다.

```bash
./run.sh check         # 로컬 설정으로 한 번 진단
sudo ./run.sh on       # 설치 또는 변경 적용, 부팅 자동 실행
./run.sh status        # 타이머 상태 확인
sudo ./run.sh logs     # 최근 기록 확인
sudo ./run.sh off      # 감시 및 부팅 자동 실행 중지
```

## 복구 조건

- 현재 Tailscale 목록에 있는 상대만 허용합니다. 자기 자신, 중복 주소, 누락된 대상은 거부합니다. Online인 상대에게만 TSMP 요청을 보냅니다.
- 기본적으로 기존 SSH 세션에 송신 대기 데이터가 있고 마지막 ACK 이후 90초 이상 지나 재전송 중인 상대가 TSMP 시간 초과일 때 장애로 셉니다. 한 대만 감시하면 기존 세션 없이 새 접속만 실패하는 경우는 감지하지 못합니다.
- 두 대 이상이면 모든 대상이 Online이고 전부 시간 초과일 때 기존 SSH 세션 없이도 장애로 셉니다. 한 대라도 응답하거나 검사 결과가 불명확하면 연속 실패 횟수를 초기화합니다. 절전 중에도 Online으로 표시되는 장비는 오탐할 수 있습니다.
- 같은 조건이 설정 횟수만큼 이어지면 진단 기록을 남기고 한 번 재시작합니다. 이후 정기 검사에서 정상 응답을 확인하고 대기 시간도 지나야 재시작을 다시 허용합니다. 로그의 peer 번호는 입력 순서입니다.

설치본은 `/usr/local/lib/tailscale-recovery/`, systemd 유닛은 `/etc/systemd/system/`, 감시 상태는 `/var/lib/tailscale-recovery/`에 저장됩니다. `off`는 설치 파일과 기록을 유지합니다.

## 로컬 테스트

```bash
bash -n run.sh
/usr/bin/python3 -B test_check.py -v
systemd-analyze verify --man=no "$PWD/tailscale-recovery.service" "$PWD/tailscale-recovery.timer"
```
