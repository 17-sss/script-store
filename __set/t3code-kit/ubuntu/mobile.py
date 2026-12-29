"""Optional Tailnet access. The caller holds the kit lock for mutations."""
import ipaddress
import json
import os
from pathlib import Path
import subprocess
import sys
from urllib.parse import urlencode

PORT = "13773"
TARGET = "127.0.0.1:3773"
TS = "/usr/bin/tailscale"
SUDO = "/usr/bin/sudo"
QR = "/usr/bin/qrencode"


def fail(message):
    raise SystemExit(message)


def read_json(*args):
    # Never echo command output or stderr on parse/CLI errors (pairing secrets).
    result = subprocess.run(args, capture_output=True, timeout=5 if args[0] == TS else None)
    if result.returncode:
        fail(f"{Path(args[0]).name} {args[1]} 실패. 서비스와 권한을 확인하세요.")
    return json.loads(result.stdout)


def serve_config():
    cfg = read_json(TS, "serve", "status", "--json")
    if not isinstance(cfg, dict):
        fail("Serve 설정을 확인할 수 없습니다.")
    return cfg


def rule():
    cfg = serve_config()
    for part in [cfg, *cfg.get("Foreground", {}).values(), *cfg.get("Services", {}).values()]:
        for key in ("Web", "AllowFunnel"):
            if any(name.endswith(":" + PORT) for name in part.get(key, {})):
                fail("13773에 Web 또는 Funnel 설정이 있습니다. 직접 확인하세요.")
        tcp = part.get("TCP", {})
        if PORT in tcp and (part is not cfg or tcp[PORT] != {"TCPForward": TARGET}):
            fail("13773에 다른 규칙이 있습니다. 기존 설정을 유지합니다.")
    return PORT in cfg.get("TCP", {})


def node(allow_stopped=False):
    status = read_json(TS, "status", "--json")
    peer = status["Self"]
    running = status["BackendState"] == "Running"
    if not (running or (allow_stopped and status["BackendState"] == "Stopped")) or not peer["ID"]:
        fail("Tailscale 연결과 로그인 상태를 확인하세요.")
    ip = next((ip for ip in status["TailscaleIPs"] if ipaddress.ip_address(ip).version == 4), None)
    if not ip or ipaddress.ip_address(ip) not in ipaddress.ip_network("100.64.0.0/10"):
        fail("기본 Tailscale IPv4 대역을 확인하세요.")
    return dict(node=peer["ID"], dns=peer["DNSName"], ip=ip, port=PORT, target=TARGET), running


def identity(profile):
    # Existing records store the full MagicDNS name. Only the host label is mutable.
    return {**profile, "dns": profile["dns"].rstrip(".").partition(".")[2].lower()}


def authorize(profile, expected):
    # Do not let a password prompt separate the final checks from the mutation.
    subprocess.run([SUDO, "-v"], check=True)
    if node(allow_stopped=expected)[0] != profile or rule() != expected:
        fail("Tailscale 설정이 변경되었습니다. 중단합니다.")


def pair(t3, url):
    if not sys.stdin.isatty() or not sys.stdout.isatty():
        fail("페어링은 기록되지 않는 대화형 터미널에서 실행하세요.")
    data = read_json(t3, "auth", "pairing", "create", "--base-url", url, "--ttl", "5m", "--json")
    link = data["pairUrl"]
    if not data["credential"] or link != url + "/pair#" + urlencode({"token": data["credential"]}):
        fail("발급 주소가 다릅니다. T3의 Sharing & access에서 링크를 폐기하세요.")
    print("iPhone T3 앱에서 직접 연결하세요. 5분간 유효한 일회용 인증정보입니다.", flush=True)
    if os.access(QR, os.X_OK) and subprocess.run(
        [QR, "-t", "ANSIUTF8"], input=link.encode(), stderr=subprocess.DEVNULL
    ).returncode == 0:
        return
    print("QR을 표시할 수 없어 수동 입력 코드를 표시합니다.")
    print("주소", url, "\n코드", data["credential"])


def main(action, state, t3):
    os.umask(0o077)
    if action == "audit":
        # A missing record is never permission to delete or adopt a forwarding rule.
        if not os.path.exists(TS):
            return
        tcp = serve_config().get("TCP", {}).get(PORT, {})
        if tcp.get("TCPForward") == TARGET:
            fail(f"상태 파일 없이 TCP {PORT} → {TARGET} 규칙이 남아 있습니다. tailscale serve status로 소유자를 확인하세요.")
        return
    profile, running = node(allow_stopped=action == "disable")
    url = f"http://{profile['ip']}:{PORT}"
    owned = state.exists()
    if owned:
        if not state.is_file() or state.stat().st_uid != os.getuid() or state.stat().st_mode & 0o077:
            fail("모바일 상태 파일의 소유권과 권한을 확인하세요.")
        if identity(json.loads(state.read_bytes())) != identity(profile):
            fail("등록된 Tailscale 기기 또는 주소가 다릅니다. 원래 프로필에서 확인하세요.")
    active = rule()
    if active and not owned:
        fail("키트가 생성하지 않은 기존 13773 규칙입니다. 변경하지 않습니다.")
    if action == "disable":
        if not running and not active and owned:
            fail("중지된 Tailscale에서 규칙을 확인할 수 없습니다. 연결 복구 후 다시 시도하세요.")
        if active:
            authorize(profile, True)
            subprocess.run([SUDO, "-n", TS, "serve", "--tcp=" + PORT, "off"], check=True, timeout=10)
            if node(allow_stopped=True)[0] != profile or rule():
                fail("포워딩이 남아 있습니다. tailscale serve status를 확인하세요.")
        if owned:
            state.unlink()
        print("모바일 포워딩 꺼짐. 기존 인증 세션은 T3에서 별도로 폐기하세요.")
        return
    if action == "enable" and not active:
        if subprocess.check_output(["ss", "-H", "-lnt", "sport = :" + PORT]):
            fail("TCP 13773을 이미 사용 중입니다.")
        print("Tailnet ACL이 허용하는 모든 기기가 T3에 접근할 수 있습니다. 재부팅 후에도 유지됩니다.")
        if not sys.stdin.isatty() or input("접근 범위 확인 후 ENABLE 입력: ") != "ENABLE":
            fail("취소했습니다.")
        authorize(profile, False)
        if not owned:
            state.parent.mkdir(parents=True, exist_ok=True)
            with state.open("x") as out:
                json.dump(profile, out)
        # Keep the record on ambiguous failure so disable can still recover.
        result = subprocess.run([SUDO, "-n", TS, "serve", "--bg", "--tcp=" + PORT, "tcp://" + TARGET])
        if node()[0] != profile:
            fail("Tailscale 프로필이 변경되었습니다. 포워딩을 직접 확인하세요.")
        active = rule()
        if not active:
            state.unlink()
            fail("모바일 포워딩이 생성되지 않았습니다.")
        if result.returncode:
            fail("명령 실패 후 규칙이 남았습니다. mobile.sh disable로 복구하세요.")
    if not active:
        print("모바일 포워딩 꺼짐")
        if action != "status" or owned:
            fail("mobile.sh enable 또는 disable로 상태를 정리하세요.")
        return
    print(f"모바일 포워딩 {url} → {TARGET} (iPhone 연결은 별도 확인)", flush=True)
    if action == "pair":
        pair(t3, url)


if __name__ == "__main__":
    try:
        main(sys.argv[1], Path(sys.argv[2]), sys.argv[3])
    except (OSError, ValueError, KeyError, TypeError, AttributeError, EOFError, subprocess.SubprocessError):
        fail("모바일 처리 실패. tailscale serve status와 키트 상태 파일을 확인하세요.")
