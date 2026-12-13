# shellcheck shell=bash
# Shared by the macOS Desktop scripts (system Bash 3.2 or newer).
policy_dir='/Library/Application Support/T3Code'
policy="$policy_dir/policy.json"
mdm='/Library/Managed Preferences/com.t3tools.t3code.plist'
policy_json='{"schemaVersion":1,"organization":"Local T3 Code privacy kit","limits":{"telemetry":false,"connect":false,"updates":{"mode":"off"}}}'
app='/Applications/T3 Code (Beta).app'
label='local.t3code-kit.otel'
agent="$HOME/Library/LaunchAgents/$label.plist"
settings="$HOME/.t3/userdata/desktop-settings.json"

fail() { printf '%s\n' "$*" >&2; exit 1; }
VERSION=$(cat "$(dirname -- "${BASH_SOURCE[0]}")/../VERSION") || fail '키트 전체를 VERSION 파일과 함께 복사하세요.'
VERSION=${VERSION%$'\r'}
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail '잘못된 VERSION 파일입니다.'
mac_user() {
  [[ $(uname -s) == Darwin && $EUID != 0 ]] || fail 'macOS 일반 사용자로 실행하세요.'
  [[ $HOME == /* && $HOME != / ]] || fail '사용자 홈 경로를 확인하세요.'
}
safe_path() {
  local path=$1
  while [[ $path != / && -n $path ]]; do
    [[ ! -L $path ]] || fail "심볼릭 링크 경로에서 중단합니다: $path"
    path=${path%/*}
  done
}
desktop_running() {
  pgrep -u "$(id -u)" -f '/T3 Code( \((Beta|Alpha|Nightly)\))?\.app/Contents/' >/dev/null
}
stopped() {
  if desktop_running; then
    fail '실행 중인 T3 Code Desktop을 Cmd+Q로 종료한 뒤 다시 시도하세요.'
  fi
}
brew_ready() {
  command -v brew >/dev/null || fail 'Homebrew가 필요합니다 (https://brew.sh).'
  export HOMEBREW_NO_ANALYTICS=1
}
cask_installed() { brew list --cask t3-code >/dev/null 2>&1; }
policy_paths() {
  safe_path "$policy"
  safe_path "$mdm"
  if [[ -e $mdm && -e $policy ]]; then fail 'MDM과 JSON 정책이 동시에 존재합니다. 관리자에게 확인하세요.'; fi
}
check_policy() {
  local path=$policy
  policy_paths
  if [[ -f $mdm ]]; then path=$mdm; fi
  [[ -f $path ]] || fail "관리 정책이 없습니다: $path"
  if [[ $path == "$policy" ]] && cmp -s "$path" <(printf '%s\n' "$policy_json"); then return; fi
  # Independently check the two limits without dumping administrator settings.
  # T3 Code validates the entire document and refuses invalid/unknown policy.
  [[ $(osascript -l JavaScript -e '
    function run(args) {
      ObjC.import("Foundation");
      let doc;
      try {
        if (args[0].endsWith(".plist")) {
          doc = ObjC.deepUnwrap($.NSDictionary.dictionaryWithContentsOfFile(args[0]));
          if (doc.Forced && doc.Forced.length === 1) doc = doc.Forced[0].mcx_preference_settings;
        } else {
          const data = $.NSData.dataWithContentsOfFile(args[0]);
          doc = JSON.parse(ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding)));
        }
        return doc.schemaVersion === 1 && typeof doc.organization === "string" &&
          doc.organization.trim() && doc.limits.telemetry === false &&
          doc.limits.connect === false ? "allowed" : "refused";
      } catch (_) { return "refused"; }
    }' "$path") == allowed ]] ||
    fail "기존 관리 정책의 telemetry 및 connect 차단을 확인하세요: $path"
}
install_policy() {
  policy_paths
  if [[ ! -e $policy && ! -e $mdm ]]; then
    # Publish a complete root-owned file without replacing a policy created concurrently.
    sudo /bin/sh -eu -c '
      dir=$1
      if [ ! -d "$dir" ]; then /bin/mkdir -m 755 "$dir"; fi
      [ ! -L "$dir" ] && [ "$(/usr/bin/stat -f "%u" "$dir")" = 0 ] || exit 1
      mode=$(/usr/bin/stat -f "%Lp" "$dir")
      [ "$((0$mode & 022))" = 0 ] || exit 1
      tmp=$(/usr/bin/mktemp "$dir/.t3-policy.XXXXXX")
      trap '\''/bin/rm -f "$tmp"'\'' EXIT
      printf "%s\n" "$2" > "$tmp"
      /bin/chmod 644 "$tmp"
      /bin/ln "$tmp" "$dir/policy.json"
    ' sh "$policy_dir" "$policy_json"
  fi
  check_policy
}
agent_contents() {
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>/bin/launchctl</string><string>setenv</string><string>T3CODE_OTEL_SDK_DISABLED</string><string>true</string></array>
<key>RunAtLoad</key><true/>
</dict></plist>
PLIST
}
check_agent() {
  safe_path "$agent"
  [[ -f $agent ]] || fail "로그인용 환경 설정 파일이 없습니다: $agent"
  agent_contents | cmp -s - "$agent" ||
    fail "로그인용 환경 설정 파일을 확인하세요: $agent"
  [[ $(launchctl getenv T3CODE_OTEL_SDK_DISABLED) == true ]] ||
    fail 'GUI OpenTelemetry 환경 변수가 꺼져 있지 않습니다. install.sh를 다시 실행하세요.'
}
install_agent() {
  local old
  safe_path "$agent"
  old=$(launchctl getenv T3CODE_OTEL_SDK_DISABLED || true)
  [[ -z $old || $old == true ]] || fail '기존 GUI T3CODE_OTEL_SDK_DISABLED 설정을 확인하세요.'
  if [[ ! -e $agent ]]; then
    mkdir -p "$(dirname "$agent")"
    (umask 077; set -C; agent_contents > "$agent")
  fi
  agent_contents | cmp -s - "$agent" || fail "기존 LaunchAgent를 보존합니다: $agent"
  if ! launchctl print "gui/$UID/$label" >/dev/null 2>&1; then
    launchctl bootstrap "gui/$UID" "$agent"
  fi
  launchctl setenv T3CODE_OTEL_SDK_DISABLED true
  check_agent
}
default_home() {
  local gui_home
  gui_home=$(launchctl getenv T3CODE_HOME || true)
  [[ ( -z ${T3CODE_HOME:-} || $T3CODE_HOME == "$HOME/.t3" ) && ( -z $gui_home || $gui_home == "$HOME/.t3" ) ]] ||
    fail '사용자 지정 T3CODE_HOME의 데이터와 설정은 직접 관리하세요.'
}
check_local() {
  default_home
  safe_path "$settings"
  [[ -f $settings ]] || fail "Desktop 설정 파일이 없습니다: $settings"
  # Desktop settings can contain JSON null, which a property-list reader cannot represent.
  [[ $(osascript -l JavaScript -e '
    function run(args) {
      ObjC.import("Foundation");
      try {
        const data = $.NSData.dataWithContentsOfFile(args[0]);
        const text = ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding));
        return JSON.parse(text).localEnvironmentEnabled === false ? "disabled" : "enabled";
      } catch (_) { return "unreadable"; }
    }' "$settings") == disabled ]] ||
    fail "Desktop을 종료하고 $settings 의 localEnvironmentEnabled를 false로 설정하세요."
}
prepare_local() {
  default_home
  safe_path "$settings"
  if [[ ! -e $settings ]]; then
    (umask 077; mkdir -p "$(dirname "$settings")")
    (umask 077; set -C; printf '%s\n' '{"localEnvironmentEnabled":false,"serverExposureMode":"local-only"}' > "$settings")
  fi
  check_local
}
app_version() { plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist"; }
check_app() {
  cask_installed || fail 'Homebrew 설치 기록을 찾지 못했습니다.'
  [[ -d $app ]] || fail '기본 /Applications 경로의 t3-code cask 설치를 확인하세요.'
  codesign --verify --deep --strict "$app" || fail '앱 코드 서명 검사 실패'
  spctl --assess --type execute "$app" ||
    fail 'macOS 앱 서명 또는 Gatekeeper 평가 실패'
  local version
  version=$(app_version)
  printf 'Desktop %s\n' "$version"
  [[ $version == "$VERSION" ]] || fail "키트 대상은 $VERSION, 설치된 Desktop은 $version 입니다."
}
install_target_cask() {
  local operation=$1 available current
  if [[ -d $app ]]; then
    current=$(app_version)
    [[ $current != "$VERSION" ]] || return 0
    [[ $current =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'Desktop 버전을 확인하세요.'
    [[ $(printf '%s\n' "$current" "$VERSION" | sort -t. -k1,1n -k2,2n -k3,3n | head -n 1) == "$current" ]] ||
      fail "설치된 Desktop $current 버전이 키트 $VERSION 보다 높아 유지합니다."
  fi
  export HOMEBREW_NO_AUTO_UPDATE=1
  available=$(brew info --cask --json=v2 homebrew/cask/t3-code | plutil -extract casks.0.version raw -o - -)
  [[ $available == "$VERSION" ]] ||
    fail "Homebrew 제공 버전 $available, 키트 목표 $VERSION. 세 기기에 같은 버전의 키트를 사용하세요."
  if [[ $operation == install ]]; then
    brew install --cask --appdir=/Applications homebrew/cask/t3-code
  else
    brew upgrade --cask --greedy --appdir=/Applications homebrew/cask/t3-code
  fi
}
