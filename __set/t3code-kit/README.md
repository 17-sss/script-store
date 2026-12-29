# T3 Code를 Ubuntu VM에서 실행하기

Ubuntu의 일반 사용자 한 계정에서 프로젝트, T3 Code 서버, Codex와 Antigravity를 관리한다. Windows와 macOS에는 Desktop만 설치한다. 각 PC의 Desktop에 기존 OpenSSH 별칭을 한 번 등록하면 T3 Connect 로그인, 공유기 포트 개방, WSL 없이 서버에 연결할 수 있다.

일상적으로는 Ubuntu와 각 PC에서 한 번 설치한 뒤 Desktop에서 저장한 환경을 열면 된다. 키트는 Ubuntu의 공식 설치 스크립트와 `t3 service install`, macOS의 Homebrew, Windows의 winget에 설치를 맡긴다. 키트가 추가하는 부분은 첫 실행 전 개인정보 설정, SSH로 시작하는 서버의 환경, 삭제 전 데이터 보호다. 재설치할 때는 일반 제거만으로 충분하며 Purge는 대화와 T3 전용 공급자 로그인을 지울 때만 사용한다.

세 OS 모두 [VERSION](VERSION)의 **0.1.16**을 사용한다. 각 기기에 같은 `t3code-kit` 폴더 전체를 복사하고 폴더 루트에서 실행한다. 설치 전 에이전트 작업을 마치고 Desktop을 종료한다. 기존 조직 정책과 충돌하면 관리자에게 병합을 요청한다. [공식 릴리스](https://github.com/pingdotgg/t3code/releases/tag/v0.1.16) · [공식 설치 문서](https://t3.codes/docs/install)

## 기존 설치 업데이트

1. 양쪽 Desktop을 완전히 종료하고 Ubuntu VM 스냅샷 등으로 데이터를 백업한다. DB 변경이 있을 수 있으므로 기존 데이터는 그대로 둔다.
2. Ubuntu에서 먼저 업데이트하고 `check`가 출력하는 서버 버전과 PID를 확인한다.

```bash
bash ubuntu/manage.sh update && bash ubuntu/manage.sh check
```

3. 각 PC에서 아래 명령을 실행한다. 이미 목표 버전이라면 `check`만 실행해도 된다.

```bash
# macOS
bash mac/manage.sh update && bash mac/manage.sh check
```

```powershell
# Windows 일반 사용자 PowerShell
.\windows\manage.ps1 update
.\windows\manage.ps1 check
```

4. 기존 SSH 별칭으로 다시 연결한다. Ubuntu에서 `bash ubuntu/manage.sh check`를 다시 실행해 접속 전후 PID와 개인정보 설정을 비교한다.

공식 호환 조건은 프로토콜 호환이다. 다만 SSH 준비 과정에서 Desktop 버전의 CLI가 서버 DB를 열 수 있어 키트는 정확히 같은 버전을 요구한다. 각 기기의 `check`는 로컬 설치만 확인한다. 별도로 실행한 앱 내 업데이트나 패키지 관리자 업데이트까지 통제하지 않으므로 위 순서로 함께 관리한다. [공식 업데이트 안내](https://github.com/pingdotgg/t3code/blob/v0.1.16/docs/user/updating.md)

## Ubuntu 서버

Codex와 Antigravity를 사용하던 계정으로 VM에 SSH 로그인한다. nvm 사용자는 원하는 Node 버전을 활성화한 셸에서 실행한다.

```bash
bash ubuntu/install.sh
bash ubuntu/manage.sh check
```

기본 홈은 `~/.t3`, 명령은 `~/.local/bin/t3`, 사용자 서비스는 `t3code.service`다. 설치 스크립트가 `/etc/t3code/policy.json`을 처음 만들거나 linger를 켤 때만 sudo가 필요하다. linger는 로그아웃과 VM 재부팅 이후에도 사용자 서비스를 유지한다. Proxmox 호스트도 재부팅한다면 VM의 **Start at boot**를 켠다.

`~/.t3/service.env`에는 주소, 포트, 개인정보 설정을 기록한다. PATH는 systemd 사용자 drop-in에 기록한다. 공식 런처가 service.env의 PATH를 무시하므로 nvm 버전이나 CLI 설치 위치가 바뀌면 설치를 다시 실행한다. `check`는 실행 중인 서버 PID, 리스너, 정책, 환경 변수와 서비스 PATH에서 찾은 CLI를 확인한다. 로그인 여부는 아래의 공급자 설정에서 확인한다. [백그라운드 서비스](https://t3.codes/docs/background-service) · [CLI](https://t3.codes/docs/cli)

```bash
bash ubuntu/manage.sh status
bash ubuntu/manage.sh stop
bash ubuntu/manage.sh start
bash ubuntu/manage.sh restart
bash ubuntu/manage.sh logs
```

Ubuntu의 `update`는 `install.sh`를 다시 실행해 공식 설치 도구와 `t3 service install`로 서비스까지 맞춘다. 지원 버전을 변경할 때는 VERSION과 함께 설치 스크립트의 커밋과 해시, Desktop 배포 여부, SSH 연결과 개인정보 설정을 재검증한다.

## macOS 클라이언트

Ventura 이상, Homebrew, 시스템 OpenSSH가 필요하다. Intel과 Apple Silicon 모두 cask의 Desktop을 사용한다. Intel Mac용 독립 CLI 설치는 필요 없다.

```bash
bash mac/install.sh
bash mac/manage.sh check
bash mac/manage.sh start
bash mac/manage.sh update
```

이미 목표 버전이면 앱을 유지한다. 설치나 변경이 필요할 때 Homebrew가 다른 버전만 제공하면 중단한다. cask ID는 `t3-code`, 안정판 번들 이름은 `T3 Code (Beta).app`이다. Homebrew가 아키텍처별 SHA-256을 확인하고 키트가 설치된 앱에 대해 `codesign`과 Gatekeeper 평가를 수행한다. 기기 정책이 없으면 sudo로 파일 정책을 만든다. Finder/Dock의 OTLP 설정에는 사용자 LaunchAgent를 사용한다. 다음 로그인에서 앱 자동 재열기가 LaunchAgent보다 먼저 일어날 수 있으므로 로그인 항목에서 자동 실행을 끄고 `manage.sh start`로 시작한다. `status`, `check`, `logs`도 지원한다. [Homebrew cask](https://formulae.brew.sh/cask/t3-code) · [정책 위치](https://t3.codes/docs/managed-policy)

## Windows 클라이언트

64비트 Windows PowerShell 5.1 또는 PowerShell 7, App Installer(winget), Windows OpenSSH Client가 필요하다. 먼저 **관리자 PowerShell**에서 기기 정책을 준비한다.

```powershell
.\windows\manage.ps1 policy
```

이후 **일반 사용자 PowerShell**에서 실행한다. 사용자 환경 변수를 처음 기록한 뒤 설치가 로그아웃을 요구하면 Windows에서 로그아웃하고 재로그인한 다음 같은 설치 명령을 다시 실행한다. 이렇게 해야 Explorer에서 처음 연 앱도 OTLP 차단 설정을 상속한다.

```powershell
.\windows\install.ps1
.\windows\manage.ps1 check
.\windows\manage.ps1 status
.\windows\manage.ps1 logs
.\windows\manage.ps1 update
```

winget ID는 `T3Tools.T3Code`이며 목표 버전은 0.1.16이다. x64와 ARM64의 사용자 설치 manifest가 각각 공식 릴리스 EXE와 SHA-256을 지정한다. 설치 후 키트는 Windows의 Get-AuthenticodeSignature로 실행 파일의 서명 유효성을 확인한다. 앱은 시작 메뉴에서 열고 업데이트 전 트레이까지 종료한다. 별도 CLI나 WSL을 설치할 필요가 없다. [WinGet manifest](https://github.com/microsoft/winget-pkgs/tree/master/manifests/t/T3Tools/T3Code/0.1.16)

## Desktop에 기존 SSH 별칭 등록

1. Windows 또는 macOS에서 **Settings → Environments → Add environment → SSH**를 선택한다.
2. Ubuntu 서비스를 설치한 계정으로 연결되는 기존 SSH Host 별칭을 선택하거나 입력한다. PC마다 최초 한 번 등록하고, 이후에는 Desktop에서 저장된 환경을 연다. SSH 키나 MFA 인증을 요청하면 평소처럼 인증한다.
3. 해당 Ubuntu 환경을 선택하고 프로젝트와 공급자를 추가한다. 터널과 페어링은 Desktop이 관리한다.

서비스가 준비돼 있으면 Desktop은 같은 계정의 기본 홈 `~/.t3`에 기록된 서버를 재사용한다. 서비스가 꺼져 있고 같은 T3 홈을 사용 중인 서버가 없으면 별도 loopback 서버를 시작할 수 있다. Desktop이 요구하는 실행 버전이 없으면 원격 런타임을 먼저 다운로드할 수도 있다. 두 방식 모두 Ubuntu 기기 정책에서 텔레메트리와 T3 Connect를 차단한다. [공식 SSH 안내](https://t3.codes/docs/remote-access#desktop-managed-ssh) · [릴리스 SSH 구현](https://github.com/pingdotgg/t3code/blob/v0.1.16/packages/ssh/src/tunnel.ts)

**별도 서버의 OTLP 및 Tailscale Serve 설정**은 Ubuntu 로그인 셸에서 가져온다. 설치 스크립트는 깨끗한 환경에서 로그인 셸을 띄워 확인하고 필요하면 Bash가 읽는 첫 로그인 파일(`~/.bash_profile`, `~/.bash_login`, `~/.profile` 순) 또는 Zsh의 `~/.zlogin`에 아래 한 줄을 추가한다. 기존 내용을 보존하며 일반 제거와 Purge 후에도 이 설정을 유지한다. 사용자 지정 시작 파일이나 다른 셸을 쓰면 해당 셸 문법으로 같은 세 변수를 내보내고 설치를 다시 실행한다. 별도 서버에서만 공급자를 찾지 못하면 Ubuntu 로그인 셸의 PATH도 확인한다. systemd의 PATH drop-in은 별도 서버에 적용되지 않는다.

```sh
export T3CODE_TELEMETRY_ENABLED=false T3CODE_OTEL_SDK_DISABLED=true T3CODE_TAILSCALE_SERVE=false
```

기존 파일이 비대화형 셸에서 일찍 `return`하거나 `exit`하면 끝에 추가한 줄이 실행되지 않는다. 이 경우 설치는 중단되고, 파일에 다른 편집이 없으면 방금 추가한 부분도 되돌린다. 위 설정을 종료문 앞에 두고 다시 실행한다.

## iPhone에서 같은 서버에 연결하기 (선택)

기본값은 꺼짐이다. 기존 Ubuntu 서비스와 DB를 그대로 사용하며 Mac과 Windows의 SSH 설정도 유지한다. Ubuntu와 iPhone이 같은 Headscale 네트워크에 연결돼 있어야 한다. **회사 Tailnet이면 먼저 ACL에서 Ubuntu TCP 13773을 본인 기기로 제한할 수 있는지 확인한다.** 허용된 다른 기기도 로그인 화면과 서버에 접근할 수 있다. 키트는 ACL을 바꾸지 않는다.

1. Ubuntu에서 다음을 실행한다. 먼저 기존 서비스 PID를 확인한다. 활성화 시 접근 범위를 확인하고 `ENABLE`을 입력한다. Serve 규칙 변경에만 sudo를 사용한다.

```bash
bash ubuntu/mobile.sh status
bash ubuntu/mobile.sh enable
bash ubuntu/mobile.sh status
```

2. iPhone에서 Tailscale을 연결하고 Safari로 상태 출력의 주소 뒤에 `/.well-known/t3/environment`를 붙여 연다. 예를 들어 `http://100.64.0.9:13773/.well-known/t3/environment`에 서버 버전이 보이면 다음 단계로 진행한다. 실패하면 같은 Headscale 프로필, 기기 온라인 여부, ACL, Shields Up 및 iOS 로컬 네트워크 권한을 확인한다. 서버의 status만으로 폰에서의 접근은 검증되지 않는다.
3. Ubuntu의 녹화되지 않는 개인 터미널에서 아래 명령을 실행한다. [공식 iPhone 앱](https://apps.apple.com/kr/app/id6787819824)에서 직접 연결을 선택해 QR을 스캔한다. Ubuntu에 `/usr/bin/qrencode`가 없으면 주소와 일회용 코드를 직접 입력한다. 주소에 `http://`를 포함한다.

```bash
# QR이 필요한 경우에만 먼저 실행
sudo apt install qrencode
```

```bash
bash ubuntu/mobile.sh pair
```

4. PC에서 쓰던 프로젝트와 스레드를 열고, 폰에서 보낸 메시지가 PC에도 나타나는지 확인한다. `bash ubuntu/manage.sh check`로 PID와 정책을 다시 확인한다. Wi-Fi를 끄고 셀룰러와 Tailscale로 재접속해 본다. Tailscale을 끄면 해당 주소로 새 연결이 실패해야 한다.

```bash
# 모바일 접속 경로만 닫기
bash ubuntu/mobile.sh disable
```

- **연결 방식** — [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve)의 영구 TCP 규칙 하나로 Tailnet 13773을 `127.0.0.1:3773`에 연결한다. 일반 LAN, Funnel, T3 Connect, T3 자체 HTTPS Serve는 켜지 않는다. HTTP는 Tailscale 터널에서 암호화된다. [iOS 2.6.2](https://github.com/pingdotgg/t3code/blob/695890a45546c3507e8e0a7a9835d39e6aa50d69/apps/mobile/src/features/connection/pairing.ts)와 서버 0.1.16은 프로토콜 2를 사용한다. 인증서가 없는 Headscale에서는 `t3 pair --tailscale`을 쓰지 않는다.
- **인증** — [공식 CLI](https://github.com/pingdotgg/t3code/blob/v0.1.16/apps/server/src/cli/auth.ts)가 발급하는 5분짜리 일회용 코드다. QR과 코드를 공유하지 않는다. 키트는 별도 인증 파일이나 로그를 만들지 않는다. [T3 자체 DB](https://github.com/pingdotgg/t3code/blob/v0.1.16/apps/server/src/persistence/AuthPairingLinks.ts)와 터미널 스크롤백에는 인증정보가 남을 수 있다. disable은 기기 인증을 폐기하지 않는다. 필요하면 **Settings → Sharing & access**에서 세션도 해제한다. Ubuntu 정책은 iOS 앱 자체의 통신까지 제어하지 않는다.
- **서비스 관리** — 재부팅과 정상적인 재시작·업데이트에서는 규칙을 유지한다. `stop`이나 기동·검증 실패 시 키트는 소유한 규칙을 해제한다. 다시 사용하려면 `enable`을 실행한다. Tailscale 장애로 확인이나 해제가 실패해도 T3 관리 명령은 경고를 출력하고 계속 진행한다. 이때 T3 중지가 성공해도 포워딩은 남을 수 있다.
- **장애 복구** — 다른 프로세스가 3773을 사용하기 전에 `tailscale serve status`를 확인한다. `bash ubuntu/mobile.sh disable`은 VPN이 꺼져 있어도 로컬 데몬에서 기기와 규칙을 확인할 수 있으면 해제를 시도한다. 확인할 수 없으면 상태 파일을 유지하므로 원래 프로필 연결을 복구한 후 다시 실행한다. 키트 밖에서 서비스를 중지하거나 서버가 갑자기 종료된 경우에도 확인이 필요하다.
- **소유권과 제거** — `~/.local/state/t3code-kit/mobile.json`은 기기 ID, DNS 이름, IP, 포트와 대상을 기록한다. 같은 DNS 도메인에서 기기 이름만 바꿔도 해제할 수 있다. 프로필을 바꾸기 전에는 먼저 해제한다. 상태 파일을 잃어버리면 동일한 규칙도 자동 삭제하지 않는다. 일반 제거와 Purge는 규칙 정리에 실패하거나 소유권이 불분명한 `13773 → 127.0.0.1:3773` 규칙이 있으면 중단한다. 규칙 소유자를 확인하고 해당 규칙만 정리한 뒤 다시 실행한다. 전체 Serve 설정을 초기화하지 않는다. 활성화 중 같은 규칙을 외부에서 다시 만들면 소유자를 구별할 수 없다.

## 구독 계정과 인증 데이터

- **Codex**는 Ubuntu에서 `codex login status`로 확인한다. 필요하면 `codex login`으로 ChatGPT에 로그인한다. Desktop의 원격 **Settings → Providers → Codex → Configure manually**에서 같은 바이너리와 기존 `CODEX_HOME`을 선택한다. 파일 기반 인증은 기본 `~/.codex/auth.json`에, 설정에 따라 OS 자격 증명 저장소에 있을 수 있다. 이 구성에는 T3 관리형 ChatGPT 연결이나 shadow home이 필요 없다. [T3의 Codex 설정](https://github.com/pingdotgg/t3code/blob/v0.1.16/docs/user/providers-codex.md) · [OpenAI 인증](https://developers.openai.com/codex/auth/)
- **Antigravity**는 기존 `agy` 1.5.1 이상(공식 권장 1.5.22 이상)이면 원격 Providers에서 활성화하고 PATH 또는 **Binary path**로 지정한다. 일괄 **Set up**은 CLI 설치를 시도하므로 기존 설치를 쓸 때는 건너뛴다. **Google account → Sign in**으로 Google 공식 인증을 완료한다. 실행 파일을 공유해도 T3 ACP 인스턴스의 로그인은 터미널 로그인과 별개다. 인스턴스 프로필은 `~/.t3/userdata/providers/antigravity/` 아래에 있다. 사용 한도 조회 시 T3는 **자체 인스턴스의 OAuth 토큰**을 전용 `usage-home`에 복사하고 권한을 0600으로 설정한다. 이 디렉터리도 인증 자료로 취급한다. [T3의 Antigravity 설정](https://github.com/pingdotgg/t3code/blob/v0.1.16/docs/user/providers-antigravity.md) · [사용량 조회 구현](https://github.com/pingdotgg/t3code/blob/v0.1.16/apps/server/src/provider/antigravityUsageLimits.ts) · [Google CLI](https://antigravity.google/docs/getting-started)

## 개인정보와 네트워크

과거 서버 분석 코드는 `~/.codex/auth.json`과 `~/.claude.json`에서 계정 식별자를 읽고 해시를 이벤트 식별자와 소유자 값에 사용했다. PR #42299에서 해당 경로를 삭제했다. **v0.1.16 소스에서 이 수정이 반영된 것을 확인했다.** 활성 상태의 분석 코드는 임의 설치 ID의 해시와 연결된 경우 T3 Connect 계정 또는 클라이언트 기기 식별자를 사용할 수 있다. 해당 PR에서 원본 OAuth 토큰이나 소스코드 전송이 확인된 것은 아니다. [수정 PR과 diff](https://github.com/pingdotgg/t3code/pull/42299/files) · [안정판 Identify.ts](https://github.com/pingdotgg/t3code/blob/v0.1.16/apps/server/src/telemetry/Identify.ts)

| 제어 | 적용 범위 |
| --- | --- |
| `limits.telemetry=false`, `T3CODE_TELEMETRY_ENABLED=false` 또는 `DO_NOT_TRACK=1` | 서버 사용량 이벤트와 릴레이 진단. 관리 정책은 앱 재시작 때 읽힌다. |
| `T3CODE_OTEL_SDK_DISABLED=true` | 사용자 지정 OTLP 수집기까지 차단한다. 표준 `OTEL_SDK_DISABLED=true`도 지원하지만 T3 전용 값이 우선한다. `observability`는 관리 정책으로 잠글 수 없다. |
| `limits.connect=false` | 해당 기기에서 T3 Connect 사용을 제한한다. SSH 접속에는 T3 계정이 필요 없다. |
| `127.0.0.1` 바인딩 | VM 서비스와 클라이언트 포워드 모두 loopback이다. 키트는 서비스의 T3CODE_TAILSCALE_SERVE도 false로 설정한다. 기존 프록시, 공유기, Tailscale Serve의 포워딩 규칙은 별도로 확인한다. |

모델 요청 시 사용자가 선택한 공급자에는 프롬프트와 작업에 필요한 코드가 전달된다. 로그인, 설치, 업데이트 확인, 활성화한 MCP, 선택적 피드백도 각자의 네트워크를 사용한다. **Settings → Labs → Agent feedback**은 Off로 유지하고 기존 환경의 Sharing & access 설정 및 저장된 경로도 확인한다. opt-out은 방화벽이 아니며 동일 계정으로 실행되는 에이전트는 그 계정의 파일 접근 권한을 갖는다. Linux 아카이브의 SHA-256은 같은 공식 릴리스가 제공하므로 배포 계정과 독립된 서명 검증까지 제공하지 않는다. [텔레메트리](https://t3.codes/docs/telemetry) · [OpenTelemetry 환경 변수 구현](https://github.com/pingdotgg/t3code/blob/v0.1.16/packages/shared/src/otelEnvironment.ts)

## 제거와 데이터

각 PC에서 원격 Environment의 자동 재연결을 끊고 Desktop을 종료한다. 내장 SSH 연결은 서버 제거 후 다시 접속하면 런타임을 재설치할 수 있다. 아래에서 해당 OS의 **한 가지** 제거 방식을 선택한다.

```bash
bash ubuntu/uninstall.sh          # 일반 제거
bash ubuntu/uninstall.sh --purge  # 데이터 정리 포함
```

```bash
bash mac/uninstall.sh
bash mac/uninstall.sh --purge
```

```powershell
.\windows\uninstall.ps1
.\windows\uninstall.ps1 -Purge
```

일반 제거는 사용자 데이터를 보존한다. Purge는 대상 경로를 먼저 보여 주고 `DELETE`를 요구한다. 대화와 첨부물은 먼저 백업한다. macOS는 대상 파일을 휴지통으로 옮긴다. 사용자 지정 경로, 다른 채널, OS 키체인, 기존 Git 프로젝트, 지정하지 않은 런타임과 독립 CLI 인증은 수동 확인 대상이다. 시스템 정책과 linger는 다른 사용자나 서비스도 사용할 수 있어 유지한다. SSH 런타임 재설치에 대비해 로그인 셸의 T3 전용 환경 변수도 유지한다.

Ubuntu에서는 공식 일반 제거도 `~/.t3/runtime`을 지운다. 독립 CLI의 홈이나 SSH·에이전트 설정의 링크 대상이 삭제 범위와 겹치면 키트가 먼저 중단한다. 사용자 지정 `CODEX_HOME`·`GEMINI_HOME`은 평소와 같은 값으로 내보낸 셸에서 제거한다. macOS·Windows의 선택적 Purge는 보호할 SSH·에이전트 폴더 안에 심볼릭 링크나 Windows reparse point가 있으면 중단한다. 이런 PC에서도 일반 제거로 앱만 지울 수 있다.

| 위치 | 내용 |
| --- | --- |
| 모든 OS의 사용자 홈 `.t3/userdata/` | 대화 DB `statev2.sqlite`, `settings.json`, `attachments/`, `logs/`, `secrets/`, 공급자 프로필. Desktop에는 `desktop-settings.json`도 있다. |
| `.t3/worktrees/`, `.t3/caches/`, `.t3/runtime/`, `.t3/ssh-launch/` | Git 작업 사본, 체크아웃/공급자 캐시, 버전별 실행 파일, 내장 SSH 실행 기록. worktree에는 미커밋 코드가 있을 수 있다. |
| macOS `~/Library/Application Support/t3code-v2/`; Windows `%APPDATA%\t3code-v2\` | Electron 프로필, 저장된 연결 관련 상태와 캐시. 이전 Alpha 프로필이나 다른 채널이 별도로 남을 수 있다. |
| Ubuntu `~/.config/systemd/user/t3code.service`; macOS `/Library/Application Support/T3Code/policy.json`; Windows `C:\Program Files\T3Code\policy.json` | 사용자 유닛 또는 기기 정책. macOS 관리 프로파일, Windows HKLM 정책과 파일 정책이 동시에 있으면 충돌한다. |

[서버 경로 정의](https://github.com/pingdotgg/t3code/blob/v0.1.16/apps/server/src/config.ts) · [Desktop 프로필 경로](https://github.com/pingdotgg/t3code/blob/v0.1.16/apps/desktop/src/app/DesktopUserData.ts)

## 문제 해결과 검증 범위

- **서버가 기동하지 않을 때**는 `bash ubuntu/manage.sh status`로 유닛과 실제 로그 경로를 확인한다. `logs`는 systemd 상태 전환만 표시한다. 상세 로그는 보통 `~/.t3/userdata/logs/boot-service.log`에 있고 프로젝트 경로나 작업 문맥이 포함될 수 있다. `install.sh`가 복구 디렉터리를 출력하면 기존 설정 사본을 보존하고, 충돌한 설정을 확인한 뒤 재실행한다.
- **client-only 설정 충돌**이 표시되면 앱을 종료한 상태에서 `~/.t3/userdata/desktop-settings.json`의 다른 키를 보존하고 `localEnvironmentEnabled`만 `false`로 설정한 후 설치를 다시 실행한다. 정책이 충돌하면 기존 파일이나 MDM/GPO를 삭제하지 말고 관리자에게 요청한다.
- **SSH는 되는데 Desktop이 연결되지 않을 때**는 Ubuntu 서비스 상태와 Desktop에 등록한 SSH 별칭의 사용자부터 확인한다. 별도 SSH 서버가 이미 실행 중이면 해당 Desktop의 SSH 환경에서 서버를 중지한 뒤 Ubuntu 서비스를 시작한다.
- **ServerOwnsDatabaseError**가 뜨면 DB를 지우거나 잠금을 강제로 풀지 않는다. 격리된 Linux에서 0.1.15 서버가 실행 중일 때 0.1.16 CLI의 페어링 코드 발급이 이 오류로 실패했다. 서버를 0.1.16으로 올린 뒤에는 두 CLI 모두 발급에 성공했다. 두 Desktop의 전체 기능 호환성은 확인하지 않았다.
- **Purge가 중단되면** 표시된 경로가 실제 프로젝트이거나 공유 서비스가 사용하는지 확인한다. Ubuntu의 기본 worktrees, macOS와 Windows의 다른 채널 및 공유 경로, gitdir 파일을 쓰는 linked worktree는 별도 백업 대상이다. macOS와 Windows의 `logs`는 경로나 파일 목록만 보여 준다.

| 대상 | 확인한 항목 |
| --- | --- |
| Ubuntu | Bash 문법, ShellCheck, 임시 HOME과 모의 systemd에서 반복 설치·제거, 재기동, 고정 버전 복구, 실패/충돌 및 purge 보호. 공식 아카이브의 SHA-256을 대조한 뒤 외부망과 실제 홈이 없는 Linux x64 네임스페이스에서 v0.1.16 서비스 런처 실행. 실제 자식 PID의 환경, loopback 리스너, 로드된 정책, 일회용 코드 사용 시 HTTP 200과 재사용 시 401 확인. v0.1.16 원격 SSH 런처가 기존 PID를 재사용하고, 서비스 중지 후 Bash와 Zsh 로그인 설정을 상속한 별도 서버를 기동하는 경우도 검증했다. |
| macOS | Bash 문법, ShellCheck, 모의 Homebrew/launchctl로 재설치, 업데이트, 시작, 정책 충돌, 취소, 데이터 보존 확인. |
| Windows | Linux용 PowerShell 7.4.13 파서, PSScriptAnalyzer 1.24.0, 5.1 호환성 정적 검사, 모의 패키지 설치/업데이트 실패, 재실행, 심볼릭 링크와 Git 데이터 보호 확인. |
| 실기 검증 필요 | Headscale ACL과 실제 iPhone 페어링, 포워딩 재부팅 유지, Ubuntu의 실제 systemd와 재부팅 후 복구, Finder/Dock 및 Explorer 환경 상속, Windows PowerShell 5.1 실행, 실기 서명/MDM/GPO/NTFS junction, 두 실제 Desktop에서 SSH 접속, 구독 계정 로그인과 모델 응답. 전체 네트워크 트래픽이나 공급자 바이너리 내부 동작은 감사하지 않았다. |

Ubuntu 일반 사용자로 오프라인 회귀 검사를 다시 실행할 수 있다. `tests/linux-runtime.sh`에는 `bwrap`, `jq`, `curl`, `ss`, `mawk`와 SHA-256 대조 후 풀어 둔 Linux x64 아카이브 디렉터리가 필요하다.

```bash
bash tests/ubuntu.sh
bash tests/mobile.sh  # 임시 HOME, 모의 Tailscale/sudo/T3 및 가상 터미널
bash tests/linux-runtime.sh /path/to/extracted/t3-0.1.16-linux-x64
```

`tests/linux-runtime.sh`의 두 번째 인수로 해당 릴리스의 `buildRemoteLaunchScript({archiveVersion:"0.1.16"})`가 생성한 셸 파일을 주면 서비스 재사용과 SSH 대체 기동까지 검사한다.

Desktop의 인증 파일 보호 검사도 임시 홈 또는 임시 폴더에서 실행한다. macOS 스크립트의 모의 제거는 Linux 일반 사용자로 실행한다. PowerShell 테스트는 Windows에서 파일 심볼릭 링크 생성 권한이 필요하다.

```bash
bash tests/mac-purge.sh
```

```powershell
.\tests\windows-purge.ps1
```
