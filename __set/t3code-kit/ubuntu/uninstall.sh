#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
[[ $# == 0 || ( $# == 1 && $1 == --purge ) ]] || fail 'uninstall.sh [--purge]'
lock_changes
check_unit
no_other_server
# Official uninstall recursively removes runtime. Reject mount points, including
# same-device bind mounts, before either the upstream or kit removal runs.
check_tree() {
  [[ -d $1 ]] || return 0
  plain_path "$1"
  /usr/bin/python3 -I - "$1" <<'PY'
import os, re, sys
path = os.fsencode(sys.argv[1])
with open("/proc/self/mountinfo", "rb") as mounts:
    for line in mounts:
        p = re.sub(rb"\\([0-7]{3})", lambda m: bytes([int(m[1], 8)]), line.split()[4])
        if p == path or p.startswith(path + b"/"):
            sys.exit("삭제 경로 안의 마운트를 먼저 분리하세요.")

PY
  local repo
  repo=$(find -P "$1" -xdev \( -name .git -o -name HEAD -path '*/HEAD' -execdir test -d objects \; \) -print -quit)
  [[ -z $repo ]] || fail '삭제 경로에서 Git 저장소를 발견했습니다. 먼저 이동하세요.'
}
check_protected() {
  /usr/bin/python3 -I - "$@" <<'PY'
import os, sys
from pathlib import Path

# Read directory entries and link destinations only. An independent profile can
# contain a key linked into the deletion tree even when its own root is outside.
targets = {Path(item) for item in sys.argv[1:]}
if not targets:
    sys.exit(0)
home = Path.home()
protected = [home / name for name in (
    ".ssh", ".codex", ".gemini", ".gitconfig", ".config/git",
    ".profile", ".bash_profile", ".bash_login", ".bashrc",
    ".zshenv", ".zprofile", ".zlogin", ".zshrc",
)]
protected += [Path(os.environ[key]) for key in
              ("CODEX_HOME", "GEMINI_HOME", "GIT_CONFIG_GLOBAL", "GOOGLE_APPLICATION_CREDENTIALS")
              if os.environ.get(key)]

def checked_target(entry):
    # Follow each path component. A chain ending outside T3 can still use an
    # intermediate directory link that the uninstall would remove.
    current = Path("/")
    pending = list(reversed(entry.absolute().parts[1:]))
    links = 0
    while pending:
        part = pending.pop()
        current = current.parent if part == ".." else current / part
        if current in targets:
            sys.exit("독립 인증/설정이 삭제 경로를 사용합니다. 먼저 이동하세요.")
        if current.is_symlink():
            links += 1
            if links > 40:
                sys.exit("독립 인증/설정에 해석할 수 없는 링크 체인이 있습니다.")
            dest = Path(os.readlink(current))
            current = Path("/") if dest.is_absolute() else current.parent
            pending.extend(reversed(dest.parts[1:] if dest.is_absolute() else dest.parts))
    if any(current in target.parents for target in targets):
        sys.exit("삭제 경로가 독립 인증/설정 디렉터리 안에 있습니다.")
    return current

seen = set()
pending_dirs = [checked_target(root) for root in protected]
while pending_dirs:
    directory = pending_dirs.pop()
    if not directory.is_dir():
        continue
    info = directory.stat()
    identity = (info.st_dev, info.st_ino)
    if identity in seen:
        continue
    seen.add(identity)
    with os.scandir(directory) as children:
        for child in children:
            if child.is_symlink():
                pending_dirs.append(checked_target(Path(child.path)))
            elif child.is_dir(follow_symlinks=False):
                pending_dirs.append(Path(child.path))
PY
}
check_purge() {
  check_tree "$T3_HOME"
  local folder first
  # T3 also creates scratch threads without Git and in-home project checkouts.
  for folder in worktrees scratch projects workflows; do
    if [[ -d $T3_HOME/$folder ]]; then
      first=$(find -P "$T3_HOME/$folder" -mindepth 1 -print -quit)
      [[ -z $first ]] || fail "$folder 안에 작업물이 있습니다. 먼저 이동하세요."
    fi
  done
}
T3="$T3_HOME/runtime/versions/$VERSION/t3"
targets=()
if [[ -x $T3 ]]; then
  targets+=("$T3_HOME/runtime")
  for item in "$BIN" "$FRAGMENT"; do
    if [[ -e $item ]]; then targets+=("$item"); fi
  done
  # Official uninstall also removes recorded launchers that still belong to T3.
  # Only their directory entries can be unlinked, never their symlink targets.
  if [[ -f $T3_HOME/runtime/launchers ]]; then
    while IFS= read -r item || [[ -n $item ]]; do
      item=${item%$'\r'}
      if [[ -e $item || -L $item ]]; then
        directory=$(realpath -e -- "$(dirname -- "$item")")
        targets+=("$directory/${item##*/}")
      fi
    done < "$T3_HOME/runtime/launchers"
  fi
fi
if [[ -f $DROPIN ]] && owned_dropin; then targets+=("$DROPIN"); fi
if [[ ${1:-} == --purge && -d $T3_HOME ]]; then
  targets+=("$T3_HOME")
  check_protected "${targets[@]}"
  check_purge
  printf '삭제 대상: %s (대화, 설정, 캐시, 로그, T3 관리 인증 포함)\n' "$T3_HOME"
  printf '모든 Desktop/SSH 연결을 종료하고 필요한 작업물을 백업한 후 DELETE 입력: '
  read -r answer || fail '취소했습니다.'
  [[ $answer == DELETE ]] || fail '취소했습니다.'
else
  check_tree "$T3_HOME/runtime"
fi
check_protected "${targets[@]}"
mobile_if_managed disable
# Partial installs may lack a launcher. Leave ambiguous remnants for inspection.
if [[ -x $T3 ]]; then
  require_t3
  "$T3" uninstall --yes
elif [[ -e $FRAGMENT || -e $BIN || -d $T3_HOME/runtime ]]; then
  fail '실행 파일이 없거나 다른 버전입니다. install.sh로 복구 후 제거하세요.'
fi
[[ ! -e $FRAGMENT && ! -e $BIN && ! -e $T3_HOME/runtime ]] || fail '런처, 서비스 또는 runtime이 남았습니다. 수동으로 소유권을 확인하세요.'
if [[ -f $DROPIN ]] && owned_dropin; then
  rm -- "$DROPIN"
  rmdir -- "$FRAGMENT.d" 2>/dev/null || true
  systemctl --user daemon-reload
fi
# Report only PIDs. Process command lines sometimes contain credentials.
if [[ -d $T3_HOME ]]; then
  /usr/bin/python3 -I - "$T3_HOME" <<'PYCODE'
import os, pathlib, sys
root = sys.argv[1] + "/"
for proc in pathlib.Path("/proc").glob("[0-9]*"):
    try:
        exe = os.readlink(proc / "exe")
    except (FileNotFoundError, PermissionError):
        continue
    if exe.startswith(root):
        sys.exit(f"남은 T3 런타임을 먼저 종료하세요 (PID {proc.name}).")
PYCODE
fi
if [[ ${1:-} == --purge && -d $T3_HOME ]]; then
  no_other_server
  check_protected "$T3_HOME"
  check_purge
  rm -rf --one-file-system -- "$T3_HOME"
fi
if [[ -d $T3_HOME/ssh-launch ]]; then echo 'Desktop SSH 런타임 상태 디렉터리가 남았습니다 (~/.t3/ssh-launch).'; fi
echo '제거 완료. 시스템 정책, 로그인 셸의 T3 개인정보 설정, linger는 유지됩니다.'
