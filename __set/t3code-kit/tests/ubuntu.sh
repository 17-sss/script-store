#!/usr/bin/env bash
# Offline regression checks. All home files and service-manager commands are fixtures.
set -euo pipefail
kit=$(cd -- "$(dirname -- "$0")/../ubuntu" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp/home" PATH="$tmp/bin:/usr/bin:/bin"
unset XDG_CONFIG_HOME T3CODE_HOME
mkdir -p "$HOME" "$tmp/bin"
cat > "$tmp/bin/systemctl" <<'MOCK'
#!/bin/sh
case "$2" in show) printf '%s' "${MOCK_FRAGMENT:-}";; *) exit 90;; esac
MOCK
for cmd in sudo curl loginctl ss; do
  # shellcheck disable=SC2016 # HOME is resolved when the mock runs.
  printf '#!/bin/sh\ntouch "$HOME/unexpected"\nexit 91\n' > "$tmp/bin/$cmd"
done
chmod +x "$tmp/bin/"*
expect_failure() {
  if "$@" > "$tmp/output" 2>&1; then echo "Unexpected success: $*" >&2; exit 1; fi
}
# shellcheck source=../ubuntu/common.sh
source "$kit/common.sh"
mkdir -p "$T3_HOME"
printf 'OTHER="literal # value"\nexport T3CODE_HOST=0.0.0.0\nT3CODE_HOST=localhost\n' > "$T3_HOME/service.env"
render_env "$tmp/next"
grep -Fxq 'OTHER="literal # value"' "$tmp/next"
[[ $(grep -c '^T3CODE_HOST=' "$tmp/next") == 1 ]]
grep -Fxq 'T3CODE_HOST=127.0.0.1' "$tmp/next"
grep -Fxq 'T3CODE_TAILSCALE_SERVE=false' "$tmp/next"
mkdir -p "$FRAGMENT.d"
printf '[Service]\nEnvironment="PATH=%s/.local/bin:/usr/local/bin:/usr/bin:/bin"\n' "$HOME" > "$DROPIN"
owned_dropin
echo 'Environment=PRIVATE=true' >> "$DROPIN"
expect_failure owned_dropin
rm -- "$DROPIN"
cp "$tmp/next" "$T3_HOME/service.env"
render_env "$tmp/again"
cmp "$tmp/again" "$tmp/next"
# The effective required values survive reordering, quoting and unrelated entries.
tac "$tmp/next" | sed "s/^T3CODE_PORT=3773$/export T3CODE_PORT='3773' # listener/" > "$T3_HOME/service.env"
echo 'EXTRA=keep' >> "$T3_HOME/service.env"
render_env --check
echo 'T3CODE_HOST=0.0.0.0' >> "$T3_HOME/service.env"
expect_failure render_env --check
sed -i '/^T3CODE_HOST=/d' "$T3_HOME/service.env"
expect_failure render_env --check
printf 'OTHER="open\nT3CODE_HOST=inside"\n' > "$T3_HOME/service.env"
expect_failure render_env "$tmp/bad"
grep -Fxq 'T3CODE_HOST=inside"' "$T3_HOME/service.env"
# A foreign unit, newer release, or partial/colliding install never reaches sudo/curl.
export MOCK_FRAGMENT=/usr/lib/systemd/user/t3code.service
expect_failure bash "$kit/install.sh"
expect_failure bash "$kit/manage.sh" stop
unset MOCK_FRAGMENT
mkdir -p "$T3_HOME/runtime/versions/1.0.0"
expect_failure bash "$kit/install.sh"
rmdir "$T3_HOME/runtime/versions/1.0.0"
mkdir "$T3_HOME/runtime/versions/$VERSION"
touch "$T3_HOME/runtime/versions/$VERSION/save"
expect_failure bash "$kit/install.sh"
[[ -f "$T3_HOME/runtime/versions/$VERSION/save" && ! -f $HOME/unexpected ]]
expect_failure bash "$kit/uninstall.sh"
rm -r -- "$T3_HOME/runtime"
# Data-only installs support repeated removal. Protect Git worktrees and outside links.
mkdir -p "$HOME/project/.git" "$T3_HOME/worktrees/unfinished"
touch "$HOME/project/file"
expect_failure bash "$kit/uninstall.sh" --purge < /dev/null
rmdir "$T3_HOME/worktrees/unfinished"
mkdir -p "$T3_HOME/scratch/draft"
expect_failure bash "$kit/uninstall.sh" --purge <<< 'DELETE'
rmdir "$T3_HOME/scratch/draft"
export CODEX_HOME="$T3_HOME/credentials"
expect_failure bash "$kit/uninstall.sh" --purge <<< 'DELETE'
unset CODEX_HOME
mkdir -p "$T3_HOME/userdata/project/.git"
expect_failure bash "$kit/uninstall.sh" --purge < /dev/null
rmdir "$T3_HOME/userdata/project/.git" "$T3_HOME/userdata/project"
ln -s "$HOME/project" "$T3_HOME/userdata/external"
bash "$kit/uninstall.sh" >/dev/null
bash "$kit/uninstall.sh" >/dev/null
[[ -f $T3_HOME/service.env ]]
expect_failure bash "$kit/uninstall.sh" --purge <<< 'NO'
[[ -f $T3_HOME/service.env ]]
bash "$kit/uninstall.sh" --purge <<< 'DELETE' >/dev/null
[[ ! -e $T3_HOME && -f $HOME/project/file ]]
ln -s "$HOME/project" "$T3_HOME"
expect_failure bash "$kit/uninstall.sh" --purge <<< 'DELETE'
[[ -f $HOME/project/file && -L $T3_HOME && ! -e $HOME/unexpected ]]
echo 'Ubuntu offline safety checks passed.'
