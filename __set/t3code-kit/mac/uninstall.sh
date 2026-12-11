#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
mac_user
[[ $# == 0 || ( $# == 1 && $1 == --purge ) ]] || fail 'Usage: bash uninstall.sh [--purge]'
brew_ready
stopped
safe_path "$agent"
# Unload only this kit's exact LaunchAgent. The current-session opt-out stays until logout.
if [[ -e $agent ]]; then
  [[ -f $agent ]] || fail "일반 파일이 아닙니다: $agent"
  agent_contents | cmp -s - "$agent" || fail "변경된 LaunchAgent를 확인하세요: $agent"
fi

targets=()
if [[ ${1:-} == --purge ]]; then
  default_home
  server_agent="$HOME/Library/LaunchAgents/com.t3tools.t3code.service.plist"
  if [[ -e $server_agent || -L $server_agent || -e $HOME/.t3/userdata/server-runtime.json ]] ||
     launchctl print "gui/$UID/com.t3tools.t3code.service" >/dev/null 2>&1; then
    fail '로컬 T3 서버의 서비스 또는 런타임 기록이 있습니다. 공유 데이터 사용 여부를 확인하세요.'
  fi
  lock="$HOME/.t3/userdata/server-owner.sqlite"
  if [[ -e $lock ]]; then
    command -v lsof >/dev/null || fail '서버의 파일 사용 여부를 확인하려면 lsof가 필요합니다.'
    if lsof -t "$lock" >/dev/null; then fail '로컬 서버가 사용자 데이터를 사용하고 있습니다.'; fi
  fi
  for path in '/Applications/T3 Code (Nightly).app' '/Applications/T3 Code (Alpha).app' '/Applications/T3 Code.app' "$HOME/Applications/T3 Code (Nightly).app" "$HOME/Applications/T3 Code (Alpha).app" "$HOME/Applications/T3 Code.app"; do
    [[ ! -e $path ]] || fail "다른 설치본의 공유 데이터를 확인하세요: $path"
  done
  safe_path "$HOME/.Trash"
  # A provider home may deliberately live inside a Desktop directory.
  # Resolve directory links before moving anything to the Trash.
  protected=()
  for path in "$HOME/.ssh" "$HOME/.codex" "$HOME/.gemini" "${CODEX_HOME:-$HOME/.codex}" "${GEMINI_HOME:-$HOME/.gemini}"; do
    if [[ -d $path ]]; then
      physical=$(cd -P -- "$path" && pwd -P)
      protected+=("$physical")
    fi
  done
  for path in "$HOME/.t3/userdata" "$HOME/.t3/caches" "$HOME/Library/Application Support/t3code-v2" \
    "$HOME/Library/Caches/com.t3tools.t3code" "$HOME/Library/Caches/t3code-updater" \
    "$HOME/Library/HTTPStorages/com.t3tools.t3code" "$HOME/Library/Preferences/com.t3tools.t3code.plist" \
    "$HOME/Library/Saved Application State/com.t3tools.t3code.savedState"; do
    safe_path "$path"
    [[ -e $path ]] || continue
    if (( ${#protected[@]} )); then
      for physical in "${protected[@]}"; do
        [[ $physical != "$path" && $physical != "$path/"* && $path != "$physical/"* ]] ||
          fail "독립 SSH 또는 공급자 설정과 경로가 겹칩니다: $path"
      done
    fi
    # find does not follow symbolic links. Inspect before moving any state.
    markers=$(find "$path" \( -name .git -o -name worktrees -o -name HEAD \) -print -quit) ||
      fail "검사할 수 없는 경로입니다: $path"
    [[ -z $markers ]] || fail "Git 또는 worktree 자료가 있습니다. 먼저 백업하고 직접 정리하세요: $path"
    targets+=("$path")
    printf '휴지통으로 이동: %s\n' "$path"
  done
  if [[ ${#targets[@]} -gt 0 ]]; then
    printf '대화와 저장된 연결을 포함합니다. 계속하려면 DELETE 입력: '
    IFS= read -r answer || fail '취소했습니다.'
    [[ $answer == DELETE ]] || fail '취소했습니다.'
  fi
fi
if cask_installed; then brew uninstall --cask t3-code; fi
if [[ -f $agent ]]; then
  if launchctl print "gui/$UID/$label" >/dev/null 2>&1; then
    launchctl bootout "gui/$UID/$label"
  fi
  rm "$agent"
fi
if [[ ${#targets[@]} -gt 0 ]]; then
  mkdir -p "$HOME/.Trash"
  trash=$(mktemp -d "$HOME/.Trash/t3code-kit.XXXXXX")
  for path in "${targets[@]}"; do
    safe_path "$path"
    relative=${path#"$HOME"/}
    mkdir -p "$trash/$(dirname "$relative")"
    mv "$path" "$trash/$relative"
  done
  printf '복구 또는 영구 삭제 전에 확인하세요: %s\n' "$trash"
fi
[[ ! -e $app ]] || printf '남은 앱을 Finder에서 확인하세요: %s\n' "$app"
for path in "$HOME/.t3/bin/t3" "$HOME/.t3/runtime" "$HOME/.t3/worktrees"; do
  [[ ! -e $path && ! -L $path ]] || printf '공유 데이터 또는 실행 파일을 확인하세요: %s\n' "$path"
done
printf '재설치와 다른 사용자 보호를 위해 시스템 정책을 보존합니다: %s\n' "$policy"
