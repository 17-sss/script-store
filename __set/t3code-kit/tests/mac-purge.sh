#!/usr/bin/env bash
# Linux-only mock of Desktop removal. No macOS system paths are created.
set -euo pipefail
[[ $(uname -s) == Linux && $EUID != 0 ]] || { echo 'Run as an unprivileged Linux user.' >&2; exit 1; }
script=$(cd "$(dirname "$0")/../mac" && pwd)/uninstall.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp/home" PATH="$tmp/bin:/usr/bin:/bin"
unset CODEX_HOME GEMINI_HOME T3CODE_HOME
mkdir -p "$tmp/bin" "$HOME/.codex" "$HOME/.t3/userdata" "$HOME/.gemini" "$HOME/.ssh" "$HOME/profile"
printf '#!/bin/sh\necho Darwin\n' > "$tmp/bin/uname"
for cmd in pgrep launchctl; do printf '#!/bin/sh\nexit 1\n' > "$tmp/bin/$cmd"; done
cat > "$tmp/bin/brew" <<'MOCK'
#!/bin/sh
case $1 in list) exit 1;; *) touch "$HOME/unexpected"; exit 90;; esac
MOCK
chmod +x "$tmp/bin/"*
data="$HOME/.t3/userdata"
touch "$data/credential" "$HOME/profile/original"
blocked() {
  if bash "$script" --purge > "$tmp/output" 2>&1 <<< DELETE; then
    echo 'Purge unexpectedly succeeded' >&2; exit 1
  fi
  grep -Eq '공급자 (홈|설정)|심볼릭 링크 경로' "$tmp/output"
  [[ -e $data/credential && ! -e $HOME/.Trash && ! -e $HOME/unexpected ]]
}

ln -s ../.t3/userdata/credential "$HOME/.codex/auth.json"
blocked
rm "$HOME/.codex/auth.json"
ln -s "$HOME/profile" "$HOME/.gemini/nested"
ln -s "$data/credential" "$HOME/profile/auth"
blocked
rm "$HOME/profile/auth" "$HOME/.gemini/nested"
# The final file is external, but access to it needs the intermediate link.
ln -s "$HOME/profile/original" "$data/hop"
ln -s "$data/hop" "$HOME/.ssh/id_test"
blocked
rm "$HOME/.ssh/id_test"
# Failure to inspect an otherwise ordinary directory must abort too.
mkdir "$HOME/.ssh/restricted"
chmod 000 "$HOME/.ssh/restricted"
blocked
chmod 700 "$HOME/.ssh/restricted"
rmdir "$HOME/.ssh/restricted"
# Linked root or ancestor of a configured home is not safe for automated purge.
ln -s "$HOME/profile" "$HOME/linked"
export CODEX_HOME="$HOME/linked/subdir"
blocked
unset CODEX_HOME
# An unrelated outward link remains safe when the containing data moves to Trash.
bash "$script" --purge >/dev/null <<< DELETE
[[ ! -e $data && -f $HOME/profile/original && ! -e $HOME/unexpected ]]
echo 'macOS purge link checks passed (Linux mocks).'
