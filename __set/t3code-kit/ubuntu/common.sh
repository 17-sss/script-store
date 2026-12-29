#!/usr/bin/env bash
# Shared by install, manage and uninstall (Ubuntu/systemd only).
set -euo pipefail
fail() { echo "$*" >&2; exit 1; }
[[ $(uname -s) == Linux && $EUID != 0 ]] || fail 'Ubuntu 일반 사용자로 실행하세요.'
[[ $HOME =~ ^/[a-zA-Z0-9_./+-]+$ && $HOME != / && $(realpath -e -- "$HOME") == "$HOME" ]] || fail '기본 홈 경로를 확인하세요.'
VERSION=$(cat "$(dirname -- "${BASH_SOURCE[0]}")/../VERSION") || fail '키트 전체를 VERSION 파일과 함께 복사하세요.'
VERSION=${VERSION%$'\r'}
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail '잘못된 VERSION 파일입니다.'
T3_HOME="$HOME/.t3"
BIN="$HOME/.local/bin/t3"
UNIT=t3code.service
FRAGMENT="$HOME/.config/systemd/user/$UNIT"
DROPIN="$FRAGMENT.d/90-t3code-kit-path.conf"
POLICY=/etc/t3code/policy.json
STATE="$T3_HOME/userdata/server-runtime.json"
export T3CODE_TELEMETRY_ENABLED=false T3CODE_OTEL_SDK_DISABLED=true DO_NOT_TRACK=1
[[ ${T3CODE_HOME:-$T3_HOME} == "$T3_HOME" && ${XDG_CONFIG_HOME:-$HOME/.config} == "$HOME/.config" ]] || fail '사용자 지정 홈/설정 경로는 수동 관리하세요.'
export T3CODE_HOME="$T3_HOME" T3CODE_INSTALL_BIN_DIR="$HOME/.local/bin"
export PATH="$HOME/.local/bin:$PATH"

plain_path() {
  [[ $(realpath -m -- "$1") == "$1" && ! -L $1 ]] || fail "심볼릭 링크 경로를 확인하세요: $1"
}
for item in "$T3_HOME" "$T3_HOME/runtime/versions/$VERSION" "$T3_HOME/runtime/launchers" "$T3_HOME/service.env" "$BIN" "$FRAGMENT" "$DROPIN" "$STATE"; do
  plain_path "$item"
done

lock_changes() {
  exec 9<"$HOME"
  flock -n 9 || fail '같은 계정에서 다른 변경 작업이 실행 중입니다.'
}

check_unit() {
  local fragment
  fragment=$(systemctl --user show "$UNIT" -p FragmentPath --value) || [[ $? == 4 && -z $fragment ]] || fail "systemd 사용자 세션을 확인하세요."
  [[ -z $fragment || $fragment == "$FRAGMENT" ]] || fail "다른 서비스 정의가 있습니다: $fragment"
  if [[ -e $FRAGMENT ]]; then
    if ! grep -Fxq "Environment=T3CODE_HOME=$T3_HOME" "$FRAGMENT" ||
       ! grep -E '^ExecStart=.+/runtime/versions/[^/ ]+/t3 __service-launcher$' "$FRAGMENT" | grep -Fq "ExecStart=$T3_HOME/runtime/versions/"; then
      fail '기존 서비스의 소유권을 확인하세요.'
    fi
  fi
}
require_t3() {
  # Use the official pinned binary, never invoke an arbitrary t3 on PATH.
  T3="$T3_HOME/runtime/versions/$VERSION/t3"
  plain_path "$T3"
  [[ -x $T3 && -f $T3 ]] || fail '검증된 실행 파일이 없습니다. install.sh를 실행하세요.'
}
owned_dropin() {
  # The draft used the same filename with a two-line, unmarked template.
  # Accept only the literal template and its original suffix for this user.
  /usr/bin/python3 -I - "$DROPIN" "$HOME" <<'PYCODE'
import pathlib, re, sys
text = pathlib.Path(sys.argv[1]).read_bytes()
home = re.escape(sys.argv[2].encode())
pattern = (rb'(?:# t3code-kit\n)?\[Service\]\nEnvironment="PATH='
           rb'(?:/[A-Za-z0-9_./+@-]+:)*' + home + rb'/\.local/bin:/usr/local/bin:/usr/bin:/bin"\n')
sys.exit(0 if re.fullmatch(pattern, text) else 1)
PYCODE
}
check_policy() {
  /usr/bin/python3 -I - "$POLICY" <<'PY'
import json, os, stat, sys
path = sys.argv[1]
for p in (os.path.dirname(path), path):
    info = os.lstat(p)
    if stat.S_ISLNK(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022:
        sys.exit("관리 정책의 소유권/권한을 확인하세요.")
with open(path, encoding="utf-8") as f:
    limits = json.load(f).get("limits", {})
if limits.get("connect") is not False or limits.get("telemetry") is not False:
    sys.exit("기존 정책을 보존했습니다. 관리자에게 limits.connect 및 limits.telemetry=false를 요청하세요.")
if "clients" in limits and "remote" not in limits["clients"]:
    sys.exit("현재 정책에서 원격 페어링을 허용하지 않습니다.")
PY
}
no_other_server() {
  /usr/bin/python3 -I - "$STATE" <<'PY'
import json, os, sys
if os.path.isfile(sys.argv[1]):
    with open(sys.argv[1]) as f:
        state = json.load(f)
    pid = state["pid"]
    if isinstance(pid, int) and pid > 0 and os.path.exists(f"/proc/{pid}") and not state.get("serviceManaged"):
        sys.exit("실행 중인 독립/SSH 서버를 먼저 종료하세요.")
PY
}
service_check() {
  check_policy || return 1
  check_unit || return 1
  systemctl --user is-enabled --quiet "$UNIT" || fail '서비스 자동 시작 설정을 확인하세요.'
  systemctl --user is-active --quiet "$UNIT" || fail '서비스 활성 상태를 확인하세요.'
  [[ $(loginctl show-user "$(id -un)" -p Linger --value) == yes ]] || fail 'linger가 비활성 상태입니다.'
  local listener
  listener=$(ss -H -lntp 'sport = :3773')
  /usr/bin/python3 -I - "$STATE" "$VERSION" "$listener" <<'PY' || return 1
import json, os, shutil, sys
with open(sys.argv[1]) as f:
    state = json.load(f)
pid = state["pid"]
lines = sys.argv[3].splitlines()
if not (state.get("serviceManaged") and state.get("serverVersion") == sys.argv[2]
        and state.get("port") == 3773 and state.get("managedPolicy")
        and len(lines) == 1 and lines[0].split()[3] == "127.0.0.1:3773" and f"pid={pid}," in lines[0]):
    sys.exit("서비스 PID, 정책, 버전 또는 127.0.0.1:3773 리스너가 일치하지 않습니다.")
with open(f"/proc/{pid}/environ", "rb") as f:
    env = dict(item.split(b"=", 1) for item in f.read().split(b"\0") if b"=" in item)
if (env.get(b"T3CODE_TELEMETRY_ENABLED") != b"false" or env.get(b"T3CODE_OTEL_SDK_DISABLED") != b"true"
        or env.get(b"T3CODE_TAILSCALE_SERVE") != b"false"):
    sys.exit("서버 프로세스의 개인정보 설정을 확인하세요.")
print(f"T3 Code {sys.argv[2]} / PID {pid} / 127.0.0.1:3773 / telemetry off / OTel off / T3-managed Serve off")
for name in ("node", "codex", "agy"):
    print(f"{name}: {shutil.which(name, path=os.fsdecode(env.get(b'PATH', b''))) or 'PATH에서 찾지 못함'}")
PY
  "$T3" policy show | grep -F 'loaded this policy.' >/dev/null || fail '실행 중인 서버의 정책이 디스크와 다릅니다.'
}

# Desktop opens the account's login shell, then execs sh to launch the runtime.
login_privacy_ready() {
  local shell=$1 values
  values=$(env -i HOME="$HOME" USER="$(id -un)" LOGNAME="$(id -un)" PATH=/usr/bin:/bin SHELL="$shell" \
    "$shell" -l -c 'exec /usr/bin/printenv T3CODE_TELEMETRY_ENABLED T3CODE_OTEL_SDK_DISABLED T3CODE_TAILSCALE_SERVE' \
    </dev/null 2>/dev/null) || return 1
  [[ $'\n'$values == *$'\nfalse\ntrue\nfalse' ]]
}

account_login_shell() {
  local entry
  entry=$(getent passwd "$(id -u)") || fail 'SSH 계정의 로그인 셸을 확인하세요.'
  case ${entry##*/} in
    bash|zsh|ksh|fish|nu) printf '%s\n' "${entry##*:}" ;;
    *) printf '%s\n' /bin/sh ;;  # Same fallback as the Desktop SSH launcher.
  esac
}

install_login_privacy() {
  local shell profile name
  shell=$(account_login_shell)
  login_privacy_ready "$shell" && return 0
  case ${shell##*/} in
    bash|sh)
      profile="$HOME/.profile"
      if [[ ${shell##*/} == bash ]]; then
        for name in .bash_profile .bash_login; do
          if [[ -e $HOME/$name || -L $HOME/$name ]]; then profile="$HOME/$name"; break; fi
        done
      fi ;;
    zsh)
      # A custom ZDOTDIR can live outside this account's home; leave it to its owner.
      # shellcheck disable=SC2016 # Zsh expands its own login environment.
      if [[ $(env -i HOME="$HOME" PATH=/usr/bin:/bin SHELL="$shell" "$shell" -lc 'print -r -- "${ZDOTDIR:-$HOME}"' </dev/null 2>/dev/null) != "$HOME" ]]; then
        fail '사용자 지정 ZDOTDIR의 로그인 설정에 README의 T3 개인정보 변수를 추가하세요.'
      fi
      profile="$HOME/.zlogin" ;;
    *) fail '이 로그인 셸의 SSH 환경에 README의 T3 개인정보 변수를 설정한 뒤 재실행하세요.' ;;
  esac
  plain_path "$profile"
  local line='export T3CODE_TELEMETRY_ENABLED=false T3CODE_OTEL_SDK_DISABLED=true T3CODE_TAILSCALE_SERVE=false'
  local existed=no size=0 block identity
  block=$'\n# t3code-kit: Desktop SSH runtime\n'"$line"$'\n'
  if [[ -e $profile ]]; then
    [[ -f $profile && -O $profile && $(stat -c %h "$profile") == 1 ]] || fail "로그인 파일을 직접 확인하세요: $profile"
    existed=yes
    size=$(stat -c %s -- "$profile")
    if grep -Fxq "$line" "$profile"; then
      fail "기존 T3 설정을 로그인 셸이 읽지 못했습니다. 시작 파일을 확인하세요: $profile"
    fi
  fi
  (umask 077; printf '%s' "$block" >> "$profile")
  identity=$(stat -c '%d:%i' -- "$profile")
  login_privacy_ready "$shell" && return 0
  # A login script or editor can change the file during verification.
  # Remove only the exact suffix we appended to the same regular file.
  if [[ ! -L $profile && -f $profile && $(stat -c '%d:%i:%h' -- "$profile") == "$identity:1" ]] &&
     cmp -s <(tail -c "+$((size + 1))" -- "$profile") <(printf '%s' "$block"); then
    if [[ $existed == yes ]]; then truncate -s "$size" -- "$profile"; else rm -- "$profile"; fi
  fi
  fail "로그인 셸이 설정을 읽지 않았습니다. README의 export를 return 또는 exit 앞에 설정하세요: $profile"
}

render_env() {
  /usr/bin/python3 -I - "$T3_HOME/service.env" "$1" <<'PYENV'
import os, re, sys
source, dest = sys.argv[1:]
keys = dict(T3CODE_HOST="127.0.0.1", T3CODE_PORT="3773", T3CODE_LAN="false",
            T3CODE_TELEMETRY_ENABLED="false", T3CODE_OTEL_SDK_DISABLED="true", T3CODE_TAILSCALE_SERVE="false")
seen = {}
other = []
if os.path.exists(source):
    with open(source, "rb") as src:
        for line in src:
            raw = line.decode().strip()
            if raw and not raw.startswith("#"):
                m = re.fullmatch(r"""(?:export\s+)?([A-Za-z_][A-Za-z_0-9]*)\s*=\s*('[^']*'|"[^"]*"|[^'"`#]*)(?:\s*#.*)?""", raw)
                if not m:
                    sys.exit("복잡한 service.env를 자동 처리할 수 없습니다.")
                name, value = m.groups()
                if name in keys:
                    value = value.strip()
                    seen[name] = value[1:-1] if value[:1] in ('"', "'") else value
                    continue
            other.append(line if line.endswith(b"\n") else line + b"\n")
if dest == "--check":
    if seen != keys:
        sys.exit("service.env 필수값이 다릅니다. install.sh를 실행하세요.")
else:
    with open(dest, "wb") as out:
        out.writelines(other)
        for key, val in keys.items():
            out.write(f"{key}={val}\n".encode())
PYENV
}

wait_for_service() {
  local i
  for ((i=0; i<30; i++)); do
    if (service_check) >/dev/null 2>&1; then break; fi
    sleep 1
  done
  service_check
}

# Optional forwarding must not prevent managing the underlying T3 service.
MOBILE_STATE="$HOME/.local/state/t3code-kit/mobile.json"
mobile() {
  plain_path "$MOBILE_STATE"
  /usr/bin/python3 -I "$(dirname -- "${BASH_SOURCE[0]}")/mobile.py" "$1" "$MOBILE_STATE" "$T3_HOME/runtime/versions/$VERSION/t3"
}
mobile_if_managed() {
  if [[ -e $MOBILE_STATE || -L $MOBILE_STATE ]]; then
    mobile "$1"
  else
    mobile audit
  fi
}

# Run in a subshell because plain_path may call exit. Never ignore a failed
# cleanup during uninstall, where the service and recovery context disappear.
mobile_advisory() {
  if ! (mobile_if_managed "$1"); then
    echo '경고: TCP 13773 포워딩이 남아 있을 수 있습니다. tailscale serve status로 확인하고 키트가 관리 중인 규칙만 mobile.sh disable로 정리하세요.' >&2
  fi
}

activation_failed() {
  mobile_advisory disable
  fail '서비스 활성화에 실패했습니다. 서비스 상태와 설정을 확인하세요.'
}

verify_activation() {
  if ! (wait_for_service); then
    mobile_advisory disable
    check_unit
    systemctl --user stop "$UNIT"
    fail '검증 실패로 서비스를 중지했습니다. 설정을 확인하세요.'
  fi
  mobile_advisory check
}
