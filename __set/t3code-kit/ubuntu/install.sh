#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
[[ $# == 0 && ${T3CODE_VERSION:-$VERSION} == "$VERSION" ]] || fail "이 키트가 검증한 버전은 $VERSION 입니다."
for cmd in curl tar sha256sum ss systemctl loginctl; do command -v "$cmd" >/dev/null || fail "$cmd 필요"; done
lock_changes
check_unit
mobile_if_managed check
/usr/bin/python3 -I - "$T3_HOME" "$VERSION" <<'PYCODE'
import json, pathlib, re, sys
home = pathlib.Path(sys.argv[1])
target = tuple(map(int, sys.argv[2].split(".")))
versions = [d.name for d in (home / "runtime" / "versions").glob("[0-9]*")]
for path, key in (("runtime/service-state.json", "activeVersion"), ("userdata/server-runtime.json", "serverVersion")):
    file = home / path
    if file.is_file():
        with file.open() as f:
            reported = json.load(f).get(key)
        if reported:
            versions.append(reported)
for version in versions:
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or tuple(map(int, version.split("."))) > target:
        sys.exit("더 최신이거나 다른 채널의 런타임이 있습니다. 기존 설치를 보존했습니다.")
PYCODE
# An interrupted/colliding version slot could contain user files. The upstream
# installer replaces incomplete slots recursively, so require manual inspection.
slot="$T3_HOME/runtime/versions/$VERSION"
if [[ -e $slot ]]; then
  plain_path "$slot/.install-complete"
  require_t3
  [[ -f $slot/.install-complete && $(cat "$slot/.install-complete") == "$VERSION" ]] || fail "불완전한 버전 경로를 먼저 확인하세요: $slot"
fi
no_other_server
if ! systemctl --user is-active --quiet "$UNIT" && [[ -n $(ss -H -lnt 'sport = :3773') ]]; then
  fail '3773 포트를 이미 사용하고 있습니다.'
fi
umask 077
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
# Keep the reviewed installer immutable. It verifies its release archive against SHA256SUMS.
curl --proto '=https' --proto-redir '=https' -fsSL \
  'https://raw.githubusercontent.com/pingdotgg/t3code/64fe9a63cd58b36bf61ef950796c1a2f7fcfcbff/scripts/install.sh' -o "$tmp/install.sh"
(cd "$tmp" && echo '75c20796ae20c569d5b33c9b28a06b7051db98092ca7d19d665384b04b7f8d33  install.sh' | sha256sum -c -)

if [[ ! -e $POLICY && ! -L $POLICY ]]; then
  # Root creates only this policy. link() publishes it atomically and never replaces another policy.
  sudo /usr/bin/python3 -I - <<'PY'
import json, os, stat, tempfile
directory = "/etc/t3code"
os.umask(0o022)  # The policy must be readable by every T3 process.
os.makedirs(directory, 0o755, exist_ok=True)
s = os.lstat(directory)
if not stat.S_ISDIR(s.st_mode) or s.st_uid != 0 or s.st_mode & 0o022:
    raise SystemExit("안전하지 않은 정책 디렉터리")
with tempfile.NamedTemporaryFile(mode="w", dir=directory) as f:
    json.dump({"schemaVersion": 1, "organization": "t3code-kit", "limits": {"telemetry": False, "connect": False}}, f)
    f.flush()
    os.fchmod(f.fileno(), 0o644)
    os.link(f.name, directory + "/policy.json")
PY
fi
check_policy
install_login_privacy
if [[ $(loginctl show-user "$(id -un)" -p Linger --value) != yes ]]; then
  sudo loginctl enable-linger "$(id -un)"
fi
# Preserve unrelated service settings byte for byte. Reject unfamiliar multi-line
# dotenv syntax instead of editing a line that might be inside another value.
config="$T3_HOME/service.env"
mkdir -p "$T3_HOME"
stage_env=$(mktemp "$T3_HOME/.service.env.XXXXXX")
trap 'rm -rf -- "$tmp"; rm -f -- "$stage_env"' EXIT
render_env "$stage_env"
service_path="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
for agent in agy codex node; do
  if location=$(type -P "$agent"); then
    dir=$(dirname -- "$location")
    [[ $dir =~ ^/[a-zA-Z0-9_./+@-]+$ && $dir != */node_modules/.bin ]] || fail "$agent 경로를 서비스용으로 확인하세요."
    case ":$service_path:" in *":$dir:"*) ;; *) service_path="$dir:$service_path" ;; esac
  fi
done
printf '# t3code-kit\n[Service]\nEnvironment="PATH=%s"\n' "$service_path" > "$tmp/path.conf"
if [[ -e $DROPIN ]]; then
  owned_dropin || fail "기존 drop-in을 보존했습니다. 직접 확인하세요: $DROPIN"
fi
# Keep a private recovery copy through activation. A failed upgrade must not
# automatically relaunch old binaries with an unverified privacy configuration.
backup=$(mktemp -d "$T3_HOME/.kit-recovery.XXXXXX")
for item in "$config" "$DROPIN" "$FRAGMENT" "$BIN" "$T3_HOME/runtime/service-state.json" "$T3_HOME/runtime/.restart-pending"; do
  plain_path "$item"
  if [[ -f $item ]]; then cp -p -- "$item" "$backup/"; fi
done
on_exit() {
  local result=$?
  rm -f -- "$stage_env" "${staged:-}"
  rm -rf -- "$tmp"
  if (( result == 0 )); then
    rm -rf -- "$backup"
  else
    echo "기존 설정의 복구 사본: $backup" >&2
  fi
}
trap on_exit EXIT
# The official installer checks launcher ownership before replacement. Never stop
# the running service while downloading or validating the release.
env -u T3CODE_RELEASE_BASE_URL -u T3CODE_CHANNEL T3CODE_VERSION="$VERSION" sh "$tmp/install.sh"
require_t3
"$T3" policy check "$POLICY" >/dev/null
mkdir -p "$(dirname -- "$DROPIN")"
if ! cmp -s "$tmp/path.conf" "$DROPIN"; then
  staged=$(mktemp "$FRAGMENT.d/.path.XXXXXX")
  cat "$tmp/path.conf" > "$staged"
  mv -T -- "$staged" "$DROPIN"
fi
settings_changed=no
if ! cmp -s "$stage_env" "$config" || [[ -n ${staged:-} ]]; then settings_changed=yes; fi
mv -T -- "$stage_env" "$config"
systemctl --user daemon-reload
"$T3" service install
# An already-current official unit can keep the old service.env or PATH until restarted.
if [[ $settings_changed == yes ]] || ! (service_check) >/dev/null 2>&1; then
  "$T3" service restart
fi
if ! (wait_for_service); then
  check_unit
  systemctl --user stop "$UNIT"
  fail '검증 실패로 서비스를 중지했습니다. 설정을 검토한 뒤 재설치하세요.'
fi
mobile_if_managed check
