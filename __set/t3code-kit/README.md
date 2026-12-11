# T3 Code 설치 및 관리 스크립트

구성: Proxmox Ubuntu VM = 상시 실행 서버 / Windows·macOS = Desktop SSH 클라이언트.
기존 SSH config, Codex·Antigravity CLI 및 각자의 인증 정보를 변경하지 않는다.
기본 경로(`~/.t3`)와 공식 안정판, Homebrew 및 winget 설치를 전제로 한다.

## 1. Ubuntu VM

일반 사용자(기존 CLI를 설치한 계정)로 로그인한 후:

```bash
cd t3code-kit/ubuntu
bash install.sh
bash manage.sh status
```

- 공식 독립 실행형 CLI 설치(기존 npm 설치본과 중복되면 `npm uninstall -g t3`를 먼저 실행하거나 설치 후 `~/.local/bin/t3`를 우선 사용).
- systemd user service 및 linger 설정, localhost 3773 바인딩, 사용량·릴레이 텔레메트리 opt-out.
- 기존 `service.env`의 다른 설정은 보존. PATH drop-in은 현재 CLI 위치를 기준으로 생성; nvm 버전 변경 시 재설치 실행 또는 직접 수정.
- Proxmox VM Options > Start at boot를 활성화해야 호스트 재부팅 시 VM도 시작된다.
- 이전에 T3 Connect 또는 Tailscale Serve를 켰다면 별도로 연결 해제해야 한다. `bash manage.sh check`로 확인하고 기존 Tailscale 라우트도 점검. 스크립트는 신규 중계 연결을 구성하지 않으며 방화벽/SSH 설정을 바꾸지 않는다.
- 선택: 검토된 특정 안정판을 설치하려면 `T3CODE_VERSION=<version> bash install.sh`.

```bash
bash manage.sh status
bash manage.sh stop
bash manage.sh start
bash manage.sh restart
bash manage.sh logs
bash manage.sh check
bash manage.sh update
```

업데이트/재시작/삭제 전 진행 중인 에이전트 작업을 종료한다.

## 2. macOS (Desktop 전용)

Homebrew 설치 필요. 일반 사용자로 실행:

```bash
cd t3code-kit/macos
bash install.sh
bash manage.sh status
bash manage.sh update
```

Finder/Dock 실행에도 텔레메트리 비활성화를 적용하기 위해 시스템 전역 T3 Code 관리 정책을 설치한다(sudo 필요). 기존 다른 정책 파일을 덮어쓰지 않는다. MDM/GPO 등 기존 조직 정책이 있는 기기에서는 관리자와 협의 후 진행할 것. 별도 native 정책과 정책 파일이 동시에 존재하면 T3 Code가 시작하지 않을 수 있다.

## 3. Windows (Desktop 전용)

PowerShell, App Installer(winget) 필요. 일반 사용자로 실행:

```powershell
cd t3code-kit\windows
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\manage.ps1 status
powershell -NoProfile -ExecutionPolicy Bypass -File .\manage.ps1 update
```

`Bypass`는 해당 PowerShell 프로세스에만 적용된다. 스크립트를 읽고 신뢰하는 경우에만 실행한다. 사용자 환경 변수 반영을 위해 앱 종료 후 Windows 로그아웃/로그인 권장. 별도 WSL/CLI는 설치하지 않는다.

## 4. Desktop 연결 (최초 1회, 각 PC)

1. Settings > Environments > Add environment > SSH
2. 기존 `~/.ssh/config`의 Host 별칭 입력
3. Local environment 끄기(원격 전용), T3 Connect 로그인하지 않기
4. 원격 Environment를 선택하고 Providers 설정: Codex, Antigravity만 사용
5. 기존 Codex 인증 재사용 여부 확인. Antigravity는 T3 관리 ACP 런타임 및 별도 Google 인증 필요.
6. 원격 Ubuntu 프로젝트 등록. GUI 설정/인증은 자동화하지 않는다.

공식 Desktop SSH 기능은 서버를 재사용하거나 필요할 때 런타임을 설치한다. 서버/클라이언트 호환 버전을 유지하고, 서버 실행 상태와 동일한 세션인지 확인한다.

## 5. 삭제

먼저 모든 PC에서 원격 Environment를 제거/연결 해제하고 앱을 종료한다. 그렇지 않으면 Desktop이 SSH를 통해 런타임을 다시 설치할 수 있다.

```bash
# Ubuntu / macOS: 각 OS 디렉터리에서
bash uninstall.sh          # 설치 제거, 사용자 데이터 보존
bash uninstall.sh --purge  # 설치 제거 + 알려진 T3 Code 데이터 삭제
```

```powershell
# Windows 디렉터리에서
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -Purge
```

두 명령 중 원하는 하나만 실행. purge는 DELETE 입력을 요구하며 복구할 수 없다. **대화, 설정, T3 관리 인증, ~/.t3 안의 Git worktree와 미커밋 코드도 삭제될 수 있으니 반드시 먼저 백업/커밋한다.** 일반 프로젝트 디렉터리, ~/.ssh, ~/.codex, 독립 agy 인증 및 CLI는 직접 삭제하지 않는다. Windows의 reparse point는 삭제하지 않고 알려준다. 삭제 대상은 기본 경로이며 다른 채널, 수동 설치, 커스텀 데이터 경로, 다른 nvm 버전의 npm 설치, WSL, Keychain/자격 증명 관리자, 외부 전송 데이터까지 완전 삭제하는 것은 아니다. macOS 정책은 이 키트와 일치할 때만 삭제한다. Windows opt-out 환경 변수와 Ubuntu linger는 재설치 안전성/다른 서비스 보존을 위해 유지한다.

## 6. 보안 및 검증 범위

- 공식 텔레메트리 opt-out 적용은 모든 네트워크 통신 차단 또는 바이너리 보안 감사와 동등하지 않다. 공식 에이전트는 각 서비스로 통신한다. 앱의 업데이트/외부 연동 등도 별도 통신할 수 있다.
- 회사 장비의 관리자 정책과 사용 허가를 확인. 공공정보 프로젝트라도 같은 계정의 인증 파일과 다른 작업에 접근할 수 있다. 가능하면 전용 VM/사용자 및 승인 모드 사용.
- 설치 스크립트는 공식 배포 스크립트를 임시 파일로 받은 후 실행한다. 배포 스크립트/패키지 자체의 신뢰가 필요하다. 서버 바이너리의 네트워크 분석은 하지 않았다.
- 문서 확인일: 2026-12-11. Bash 구문 검증만 실제 실행; Ubuntu systemd, macOS, Windows 설치/인증 동작은 실제 기기에서 검증 필요. PowerShell 실행 검증 환경 없음.

## 공식 문서
- https://t3.codes/docs/install
- https://t3.codes/docs/background-service
- https://t3.codes/docs/remote-access
- https://t3.codes/docs/telemetry
- https://t3.codes/docs/managed-policy
- https://t3.codes/docs/providers-antigravity
