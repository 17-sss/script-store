#!/usr/bin/env bash
# Offline, unprivileged integration tests. Never invoke real Tailscale, sudo or T3.
set -euo pipefail
kit=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export SHELL=/bin/sh HOME="$tmp/home" PATH="$tmp/bin:/usr/bin:/bin"
unset XDG_CONFIG_HOME T3CODE_HOME CODEX_HOME GEMINI_HOME GOOGLE_APPLICATION_CREDENTIALS GIT_CONFIG_GLOBAL
mkdir -p "$HOME" "$tmp/bin"
cp -r "$kit/ubuntu" "$kit/VERSION" "$tmp/"
cd "$tmp"
sed -i "s|/usr/bin/tailscale|$tmp/bin/tailscale|;s|/usr/bin/sudo|$tmp/bin/sudo|;s|/usr/bin/qrencode|$tmp/bin/qrencode|" ubuntu/mobile.py
! grep -E '^((TS|SUDO|QR) = "/usr/)' ubuntu/mobile.py || exit 1
cat >>ubuntu/common.sh <<'MOCK'
login_privacy_ready() { :; }
account_login_shell() { echo /bin/bash; }
service_check() { [[ ! -e "$HOME/bad" ]]; }
check_unit() { :; }
MOCK
cat >bin/tailscale <<'MOCK'
#!/bin/bash
set -eu
case "$*" in
  'status --json') printf '{"BackendState":"%s","TailscaleIPs":["100.64.0.9"],"Self":{"ID":"9","DNSName":"vm.example."}}' "${BACKEND:-Running}" ;;
  'serve status --json') cat "$HOME/rules" ;;
  *) exit 99 ;;
esac
MOCK
cat >bin/sudo <<'MOCK'
#!/bin/bash
set -eu
if [[ $1 == -v ]]; then
  if [[ -e $HOME/race ]]; then cp "$HOME/race" "$HOME/rules"; fi
  exit 0
fi
[[ $1 == -n && $2 == "$(dirname "$HOME")/bin/tailscale" ]]
echo change >>"$HOME/actions"
if [[ -e $HOME/fail ]]; then exit 1; fi
case "${*:3}" in
  'serve --bg --tcp=13773 tcp://127.0.0.1:3773') cp "$HOME/enabled" "$HOME/rules" ;;
  'serve --tcp=13773 off') cp "$HOME/original" "$HOME/rules" ;;
  *) exit 99 ;;
esac
MOCK
# shellcheck disable=SC2016
printf '#!/bin/sh\ntest ! -e "$HOME/busy" || echo busy\n' >bin/ss
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$*" >>"$HOME/unit"\n' >bin/systemctl
chmod +x bin/*
runtime="$HOME/.t3/runtime/versions/$(tr -d '\r' <VERSION)"
mkdir -p "$runtime"
cat >"$runtime/t3" <<'MOCK'
#!/bin/bash
if [[ $* == 'uninstall --yes' ]]; then
  [[ ! -e $HOME/.local/state/t3code-kit/mobile.json ]] || exit 92
  rm -r "$HOME/.t3/runtime"
  exit
fi
[[ $* == 'auth pairing create --base-url http://100.64.0.9:13773 --ttl 5m --json' ]] || exit 91
touch "$HOME/issued"
echo '{"pairUrl":"http://100.64.0.9:13773/pair#token=TESTCODE","credential":"TESTCODE"}'
MOCK
chmod +x "$runtime/t3"
state="$HOME/.local/state/t3code-kit/mobile.json"
echo '{"TCP":{"443":{"HTTPS":true}}}' > "$HOME/original"
echo '{"TCP":{"443":{"HTTPS":true},"13773":{"TCPForward":"127.0.0.1:3773"}}}' > "$HOME/enabled"
mob() { bash ubuntu/mobile.sh "$@"; }
interactive() { printf '%s\n' "${2:-ENABLE}" | /usr/bin/script -qec "bash ubuntu/mobile.sh $1" /dev/null; }
reject() { if "$@" >output 2>&1; then echo "Unexpected success: $*"; exit 1; fi; }
cp "$HOME/original" "$HOME/rules"
mob status
mob disable
reject mob pair
reject interactive enable NO
BACKEND=Stopped reject interactive enable
touch "$HOME/busy"
reject interactive enable
mv "$HOME/busy" "$HOME/bad"
reject interactive enable
rm "$HOME/bad"
for cfg in '{"AllowFunnel":{"vm:13773":true}}' '{"Foreground":{"session":{"TCP":{"13773":{}}}}}' '{"Web":{"vm:13773":{}}}' '{"TCP":{"13773":{"TCPForward":"127.0.0.1:3773"}}}' 'bad-json'; do
  echo "$cfg" >"$HOME/rules"
  reject interactive enable
  reject mob disable
done
[[ ! -e $HOME/actions && ! -e $state ]]
cp "$HOME/original" "$HOME/rules"
touch "$HOME/fail"
reject interactive enable
[[ ! -e $state ]]
rm "$HOME/fail"
interactive enable
mob enable
mob status
bash ubuntu/manage.sh check
[[ $(stat -c %a "$state") == 600 && $(wc -l <"$HOME/actions") == 2 ]]
reject mob pair
[[ ! -e $HOME/issued ]]
[[ $(interactive pair) == *TESTCODE* ]]
cat >bin/qrencode <<'MOCK'
#!/bin/bash
[[ $* == '-t ANSIUTF8' && $(cat) == 'http://100.64.0.9:13773/pair#token=TESTCODE' ]] || exit 3
echo QR_OK
MOCK
chmod +x bin/qrencode
out=$(interactive pair)
[[ $out == *QR_OK* && $out != *TESTCODE* ]]
! grep -q TESTCODE "$state" || exit 1
echo '{"TCP":{"13773":{"TCPForward":"127.0.0.1:9999"}}}' >"$HOME/race"
reject mob disable
reject bash ubuntu/manage.sh stop
[[ -f $state && ! -e $HOME/unit ]]
rm "$HOME/race"
cp "$HOME/enabled" "$HOME/rules"
mv "$state" "$HOME/keep"
ln -s "$HOME/keep" "$state"
reject mob disable
rm "$state"
mv "$HOME/keep" "$state"
touch "$HOME/fail"
reject mob disable
[[ -f $state ]]
rm "$HOME/fail"
bash ubuntu/manage.sh stop
grep -Fq -- '--user stop t3code.service' "$HOME/unit"
mob disable
cmp "$HOME/original" "$HOME/rules"
[[ ! -e $state ]]
mkdir -p "$HOME/.t3/userdata" "$HOME/.ssh" "$HOME/.codex"
touch "$HOME/.t3/userdata/keep" "$HOME/.ssh/config" "$HOME/.codex/auth.json"
cp "$runtime/t3" fixture
for mode in normal purge; do
  mkdir -p "$runtime"
  cp fixture "$runtime/t3"
  interactive enable
  reject bash ubuntu/uninstall.sh --purge <<< NO
  [[ -f $state ]]
  if [[ $mode == normal ]]; then
    bash ubuntu/uninstall.sh
    [[ -e $HOME/.t3/userdata/keep ]]
  else
    bash ubuntu/uninstall.sh --purge <<< DELETE
    [[ ! -e $HOME/.t3 ]]
  fi
  [[ ! -e $state && -f $HOME/.ssh/config && -f $HOME/.codex/auth.json ]]
  cmp "$HOME/original" "$HOME/rules"
done
echo 'PASS mobile lifecycle, ownership, privacy and collisions'
