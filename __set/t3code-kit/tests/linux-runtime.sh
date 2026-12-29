#!/usr/bin/env bash
# Supply an extracted, checksum-verified Linux release. No host service or network needed.
set -euo pipefail
[[ ( $# == 1 || $# == 2 ) && -x $1/t3 && $EUID != 0 ]] || { echo 'Usage (non-root): bash linux-runtime.sh EXTRACTED_RELEASE_DIR [REMOTE_LAUNCH_SCRIPT]' >&2; exit 2; }
release=$(realpath -e -- "$1")
kit=$(cd "$(dirname "$0")/../ubuntu" && pwd)
ssh_mount=()
if [[ $# == 2 ]]; then ssh_mount=(--ro-bind "$(realpath -e "$2")" /remote-launch.sh); fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/etc/t3code"
printf 'test:x:%s:%s::/home/test:/bin/bash\n' "$(id -u)" "$(id -g)" > "$tmp/etc/passwd"
printf '%s\n' '{"schemaVersion":1,"organization":"kit-test","limits":{"telemetry":false,"connect":false}}' >"$tmp/etc/t3code/policy.json"

# Ubuntu x64 filesystem layout. The test sees a fresh home, a private PID namespace
# and loopback only. The parent shell supplies no user profiles or credentials.
bwrap --unshare-all --die-with-parent --clearenv --setenv HOME /home/test --setenv USER test \
  --setenv PATH /usr/bin:/bin --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib \
  --symlink usr/lib64 /lib64 --ro-bind "$tmp/etc" /etc --tmpfs /home --dir /home/test \
  --ro-bind "$kit/../VERSION" /VERSION --ro-bind "$kit" /kit "${ssh_mount[@]}" --ro-bind "$release" /release --proc /proc --dev /dev \
  --tmpfs /tmp --chdir /home/test /bin/bash -eu -o pipefail <<'TEST'
umask 077
# Run the same helper install.sh uses in a clean account, including a repeat install.
(
  source /kit/common.sh
  # An early return skips the opt-outs. Failed setup must preserve the file exactly.
  printf 'export EXISTING_AGENT=keep\nreturn 0' > "$HOME/.bash_profile"
  chmod 640 "$HOME/.bash_profile"
  cp "$HOME/.bash_profile" /tmp/before
  if (install_login_privacy); then echo 'Unexpected login setup success' >&2; exit 1; fi
  cmp /tmp/before "$HOME/.bash_profile"
  [[ $(stat -c %a "$HOME/.bash_profile") == 640 ]]
  echo '# existing login settings' > "$HOME/.bash_profile"
  install_login_privacy
  cp "$HOME/.bash_profile" /tmp/first
  install_login_privacy
  cmp /tmp/first "$HOME/.bash_profile"
  grep -Fxq '# existing login settings' /tmp/first
  login_privacy_ready "$(account_login_shell)"
)
export T3CODE_HOME="$HOME/.t3" T3_BOOT_SERVICE_UNIT=t3code.service
version=$(tr -d '\r' </VERSION)
runtime="$T3CODE_HOME/runtime/versions/$version"
mkdir -p "$runtime"
cp -a /release/. "$runtime/"
echo "$version" >"$runtime/.install-complete"
t3="$runtime/t3"
test "$("$t3" --version)" = "t3 v$version"
"$t3" policy check /etc/t3code/policy.json >/dev/null
echo "$version" >"$T3CODE_HOME/runtime/current-version"
cat >"$T3CODE_HOME/service.env" <<'ENV'
T3CODE_PORT=3773
T3CODE_HOST=127.0.0.1
T3CODE_LAN=false
T3CODE_TAILSCALE_SERVE=false
T3CODE_TELEMETRY_ENABLED=false
T3CODE_OTEL_SDK_DISABLED=true
ENV
"$t3" __service-launcher >/tmp/launcher.log 2>&1 &
launcher=$!
trap 'kill "$launcher" 2>/dev/null || true' EXIT
state="$T3CODE_HOME/userdata/server-runtime.json"
for ((i=0; i<30; i++)); do
  if [[ -s $state ]] && curl -fsS http://127.0.0.1:3773/ -o /dev/null 2>/dev/null; then break; fi
  kill -0 "$launcher"
  sleep 1
done
jq -e --arg version "$version" '.serviceManaged and .serverVersion == $version and .port == 3773 and .managedPolicy != null' "$state" >/dev/null
pid=$(jq -re .pid "$state")
ssh_launch() {
  # Desktop execs the account login shell and feeds the launcher to sh on stdin.
  env -i HOME="$HOME" PATH=/usr/bin:/bin SHELL=/bin/bash USER=test \
    /bin/bash -lc 'exec sh -s -- fixture' </remote-launch.sh
}
if [[ -f /remote-launch.sh ]]; then
  result=$(ssh_launch)
  jq -e '.serverKind == "external" and .remotePort == 3773' <<<"$result" >/dev/null
  [[ $(jq -re .pid "$state") == "$pid" ]]
fi
bindings=$(ss -H -lntp 'sport = :3773')
[[ $(mawk '{print $4}' <<<"$bindings") == 127.0.0.1:3773 && $bindings == *"pid=$pid,"* ]]
tr '\0' '\n' <"/proc/$pid/environ" >/tmp/env
grep -Fxq 'T3CODE_TELEMETRY_ENABLED=false' /tmp/env
grep -Fxq 'T3CODE_OTEL_SDK_DISABLED=true' /tmp/env
grep -Fxq 'T3CODE_TAILSCALE_SERVE=false' /tmp/env
"$t3" policy show | grep -F 'loaded this policy.' >/dev/null
# Exercise the same pairing path as mobile.sh with a Tailnet Host and no token files.
python3 -I - "$t3" <<'PY'
import http.client, json, subprocess, sys
url = "http://100.64.0.9:13773"
issued = json.loads(subprocess.check_output([
    sys.argv[1], "auth", "pairing", "create", "--base-url", url, "--ttl", "5m", "--json"
]))
assert issued["pairUrl"] == url + "/pair#token=" + issued["credential"]
def exchange():
    conn = http.client.HTTPConnection("127.0.0.1", 3773, timeout=5)
    conn.request("POST", "/api/auth/browser-session", json.dumps({"credential": issued["credential"]}),
                 {"Content-Type": "application/json", "Host": "100.64.0.9:13773"})
    response = conn.getresponse()
    cookie = response.getheader("Set-Cookie", "").split(";")[0]
    conn.close()
    return response.status, cookie
status, cookie = exchange()
assert status == 200 and cookie
conn = http.client.HTTPConnection("127.0.0.1", 3773, timeout=5)
conn.request("GET", "/api/auth/session", headers={"Cookie": cookie})
assert json.load(conn.getresponse())["authenticated"]
assert exchange()[0] == 401
PY
if [[ -f /remote-launch.sh ]]; then
  kill "$launcher"
  wait "$launcher" || true
  trap - EXIT
  result=$(ssh_launch)
  jq -e '.serverKind == "managed"' <<<"$result" >/dev/null
  managed=$(jq -re .pid "$state")
  [[ $managed != "$pid" ]]
  tr '\0' '\n' <"/proc/$managed/environ" >/tmp/env
  for setting in T3CODE_TELEMETRY_ENABLED=false T3CODE_OTEL_SDK_DISABLED=true T3CODE_TAILSCALE_SERVE=false; do
    grep -Fxq "$setting" /tmp/env
  done
  "$t3" policy show | grep -F 'loaded this policy.' >/dev/null
  echo 'PASS: Desktop SSH reused the service and launched a separate privacy-configured runtime after stop'
fi
echo 'PASS: service launcher, loopback PID, privacy environment, loaded policy and single-use pairing'
TEST
