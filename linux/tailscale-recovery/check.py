"""시스템 서비스에서 인자 없이 실행할 때만 복구한다."""
import configparser
from dataclasses import dataclass
from datetime import datetime
import ipaddress
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

# -I excludes the script directory. The installed helper lives beside this file.
if __name__ == '__main__':
    sys.path.insert(0, str(Path(__file__).resolve().parent))
import incident

STATE = Path('state.json')
CONFIG = Path('/usr/local/lib/tailscale-recovery/settings.ini')


def run(*args, timeout=5):
    return subprocess.run(args, capture_output=True, text=True, timeout=timeout,
                          env={'PATH': '/usr/sbin:/usr/bin:/sbin:/bin', 'LC_ALL': 'C'})


@dataclass(frozen=True)
class Settings:
    peers: tuple
    ssh_port: int = 22
    failures: int = 3
    cooldown_minutes: int = 30
    check_gateway: bool = False
    headscale_host: str = ''
    max_reports: int = 0


def load_config(path):
    ini = configparser.ConfigParser(interpolation=None)
    with path.open(encoding='utf-8') as source:
        ini.read_file(source)
    if ini.sections() != ['monitor'] or ini.defaults():
        raise SystemExit('[monitor] 섹션 하나만 사용하세요.')
    section = ini['monitor']
    if set(section) - {'peers', 'ssh_port', 'failures', 'cooldown_minutes', 'check_gateway', 'headscale_host', 'max_reports'}:
        raise SystemExit('지원하지 않는 설정이 있습니다. settings.ini.example을 확인하세요.')
    ips = tuple(a.strip() for a in section.get('peers', '').split(','))
    if not 1 <= len(ips) <= 4 or len(set(ips)) != len(ips) or not all(ips):
        raise SystemExit('peers에 중복 없는 상대 IPv4 주소 1~4개를 입력하세요.')
    try:
        for ip in ips:
            if str(ipaddress.IPv4Address(ip)) != ip:
                raise ValueError
        cfg = Settings(ips, section.getint('ssh_port', 22), section.getint('failures', 3),
                       section.getint('cooldown_minutes', 30), section.getboolean('check_gateway', False),
                       section.get('headscale_host', ''), section.getint('max_reports', 0))
    except ValueError:
        raise SystemExit('peers의 IPv4 형식과 숫자 및 불리언 설정을 확인하세요.')
    if not (1 <= cfg.ssh_port <= 65535 and cfg.failures >= 2 and cfg.cooldown_minutes >= 1):
        raise SystemExit('ssh_port는 1~65535, failures는 2 이상, cooldown_minutes는 1 이상입니다.')
    if cfg.max_reports < 0:
        raise SystemExit('max_reports는 0 이상입니다.')
    if cfg.headscale_host and (len(cfg.headscale_host) > 253 or not all(
            re.fullmatch(r'[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?', label)
            for label in cfg.headscale_host.split('.'))):
        raise SystemExit('headscale_host에는 HTTPS 호스트명만 입력하세요.')
    return cfg


def snapshot(ips):
    result = run('tailscale', 'status', '--json')
    result.check_returncode()
    data = json.loads(result.stdout)
    local = next((a for a in data['Self']['TailscaleIPs'] if ':' not in a), None)
    if not local or local in ips or data['BackendState'] != 'Running':
        raise SystemExit('로컬 IPv4 또는 대상 설정 오류이거나 Tailscale 실행 상태가 아닙니다. 복구 생략')
    if not isinstance(data.get('Peer'), dict):
        raise SystemExit('Tailscale 대상 목록을 확인할 수 없습니다. 복구 생략')
    peers = {a: p for p in data['Peer'].values() for a in p['TailscaleIPs']}
    if any(a not in peers for a in ips):
        raise SystemExit('대상 IP를 현재 Tailscale 목록에서 찾지 못했습니다. 복구 생략')
    return local, {a: peers[a] for a in ips}


def endpoint(address):
    host, _, port = address.rpartition(':')
    if host.startswith('[') and host.endswith(']'):
        host = host[1:-1]
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return None, port
    return str(getattr(ip, 'ipv4_mapped', None) or ip), port


def stalled(output, local, ips, port=22, evidence=None):
    # ss -i prints TCP details on the line after each socket.
    remote = None
    found = set()
    for line in output.splitlines():
        cols = line.split()
        if len(cols) >= 5 and cols[0] == 'ESTAB':
            addr, _ = endpoint(cols[4])
            send_q = cols[2]
            remote = addr if (endpoint(cols[3]) == (local, str(port)) and addr in ips and int(cols[2]) > 0) else None
        elif remote:
            fields = dict(x.split(':', 1) for x in cols if ':' in x)
            if (int(fields.get('lastack', '0')) >= 90000
                    and int(fields.get('retrans', '0').split('/')[0]) > 0):
                found.add(remote)
                if evidence is not None:
                    row = {'send_q_bytes': int(send_q), 'last_ack_ms': int(fields['lastack']),
                           'retransmitting': int(fields['retrans'].split('/')[0])}
                    total = fields['retrans'].partition('/')[2]
                    if total.isdigit():
                        row['retrans_total'] = int(total)
                    for key in ('bytes_acked', 'bytes_retrans', 'bytes_received', 'rto'):
                        if fields.get(key, '').isdigit():
                            row[key] = int(fields[key])
                    evidence.setdefault(remote, []).append(row)
            remote = None
    return found


def probe(addr, details=None):
    info = details if details is not None else {}
    try:
        r = run('tailscale', 'ping', '--tsmp', '--c=1', '--timeout=3s', addr, timeout=6)
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        info['error'] = type(exc).__name__
        return 'unknown'
    output = r.stdout.strip()
    if r.returncode == 0 and output.startswith('pong from '):
        latency = re.search(r' in (\d+(?:\.\d+)?)(ms|s)$', output)
        if latency:
            info['latency_ms'] = round(float(latency[1]) * (1000 if latency[2] == 's' else 1), 3)
        return 'ok'
    if (r.returncode == 1 and output == f'ping "{addr}" timed out'
            and r.stderr.strip() in ('', 'no reply')):
        return 'timeout'
    info['error'] = 'unexpected_output' if not r.returncode else 'cli_error'
    return 'unknown'


def disco_probe(addr):
    """A peer marked Online may have gone to sleep since the last map update."""
    try:
        result = run('tailscale', 'ping', '--c=1', '--until-direct=false', '--timeout=2s', addr, timeout=4)
    except (OSError, subprocess.SubprocessError, ValueError):
        return 'unknown'
    response = result.stdout.strip()
    if result.returncode == 0 and re.fullmatch(
            rf'pong from .+ \({re.escape(addr)}(?:, [0-9]+)?\) via .+ in .+', response):
        return 'ok'
    if result.returncode == 1 and response == f'ping "{addr}" timed out':
        return 'timeout'
    return 'unknown'


def other_ssh(output, local, port, ips):
    for line in output.splitlines():
        fields = line.split()
        if len(fields) >= 5 and fields[0] == 'ESTAB' and endpoint(fields[3]) == (local, str(port)):
            if endpoint(fields[4])[0] not in ips:
                return True
    return False


def renewed_stall(state, now, cooldown_minutes, index):
    """Require evidence of traffic after the restart, then a fresh one-way stall."""
    if now - state['retry_after_success'] < max(30, cooldown_minutes) * 60:
        return False
    history = state.get('history', [])
    if len(history) < 2 or any(len(s.get('peers', [])) <= index for s in history[-2:]):
        return False
    previous, current = (sample['peers'][index] for sample in history[-2:])
    stamp = current.get('last_handshake')
    if (not stamp or stamp != previous.get('last_handshake')
            or 'TxBytes' not in previous or 'TxBytes' not in current):
        return False
    handshake = datetime.fromisoformat(stamp)
    return (handshake.tzinfo is not None and state['retry_after_success'] < handshake.timestamp() <= now
            and current.get('RxBytes', 0) > 0 and current['RxBytes'] == previous.get('RxBytes')
            and current['TxBytes'] > previous['TxBytes'])


def evaluate(state, results, stuck, now, failures=3, cooldown_minutes=30):
    # Never count missed timer intervals, offline clients or CLI errors as outages.
    if 'ok' in results.values():
        state['locked'] = False
        state.pop('retry', None)
        state.pop('retry_after_success', None)
    failed = {a for a, result in results.items() if result == 'timeout'}
    reason = ''
    if len(failed) == len(results) >= 2:
        reason = 'all'
    elif failed & stuck and set(results.values()) <= {'timeout', 'offline'}:
        reason = 'ssh-' + sorted(failed & stuck)[0]
    renewed = state.get('retry_after_success', False)
    if renewed and reason:
        if reason != state.get('retry') or not reason.startswith('ssh-'):
            reason = ''
        elif not renewed_stall(state, now, cooldown_minutes, list(results).index(reason[4:])):
            reason = ''
    consecutive = (state.get('reason') == reason and 40 <= now - state.get('at', 0) <= 100)
    count = (state.get('count', 0) + 1 if consecutive else 1) if reason else 0
    state.update(reason=reason, at=now, count=count)
    attempts = state.get('attempts', [state['last']] if 'last' in state else [])
    state['attempts'] = [t for t in attempts if now - t < 3600]
    if len(state['attempts']) >= 2:
        return False
    threshold = max(3, failures) if renewed else failures
    if count < threshold or ('last' in state and now - state['last'] < cooldown_minutes * 60):
        return False
    if state.get('locked') and state.get('retry') != reason:
        return False
    state['attempts'].append(now)
    state['retried'] = bool(state.get('locked'))
    state['renewed_stall'] = bool(state.pop('retry_after_success', None))
    state.pop('retry', None)
    state.update(locked=True, last=now, count=0)
    return True


def persist(state):
    tmp = STATE.with_suffix('.tmp')
    tmp.write_text(json.dumps(state))
    tmp.replace(STATE)


def attempt(state, path, report):
    print('연속 장애 확인. 실행 중인 tailscaled만 재시작 시도', flush=True)
    try:
        result = run('systemctl', 'try-restart', 'tailscaled.service', timeout=22)
        report.update(restart='command_ok' if result.returncode == 0 else 'command_failed',
                      returncode=result.returncode)
        result.check_returncode()
    except subprocess.TimeoutExpired:
        report['restart'] = 'command_timeout'
        raise
    except OSError:
        report['restart'] = 'command_error'
        raise
    finally:
        finished = time.time()
        report['command_finished_at'] = incident.utc(finished)
        incident.save(path, report)
        print('restart:', report['restart'], flush=True)
        # A timeout or killed systemctl can leave a restart job running.
        failed = report['restart'] == 'command_error' or report.get('returncode', 0) > 0
        renewed = report['restart'] == 'command_ok' and state['reason'].startswith('ssh-')
        if not state['retried'] and (failed or renewed):
            state['retry'] = state['reason']
            if renewed:
                state['retry_after_success'] = finished
            persist(state)


def main(mode, cfg):
    ips = cfg.peers
    if mode == 'validate':
        for tool in (['ip', 'ping'] if cfg.check_gateway else []) + (['curl'] if cfg.headscale_host else []):
            if not shutil.which(tool):
                raise SystemExit('선택 검사에 필요한 명령이 없습니다 — ' + tool)
        snapshot(ips)
        print('감시 대상', len(ips), '대')
        return
    state = json.loads(STATE.read_text()) if mode == 'timer' and STATE.exists() else {}
    errors, sockets = {}, {}
    details = {a: {} for a in ips}
    results = {}
    stage = 'status'
    try:
        local, peers = snapshot(ips)
        for a, p in peers.items():
            if type(p.get('Online')) is not bool:
                results[a] = 'unknown'
                details[a]['error'] = 'missing_online'
            else:
                results[a] = probe(a, details[a]) if p['Online'] else 'offline'
            if results[a] == 'timeout':
                details[a]['disco'] = disco_probe(a)

        # Reconnection or a new SSH login can occur while sequential probes run.
        stage = 'ss'
        tcp = run('ss', '-Htin', f'sport = :{cfg.ssh_port}')
        tcp.check_returncode()
        stuck = stalled(tcp.stdout, local, ips, cfg.ssh_port, sockets)
        unmonitored = other_ssh(tcp.stdout, local, cfg.ssh_port, ips)
    except (SystemExit, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        if mode != 'timer':
            raise
        errors[stage] = 'invalid_status' if isinstance(exc, SystemExit) else type(exc).__name__
        if stage == 'status':
            local = (state.get('policy') or [None])[0]
            peers = {a: {} for a in ips}
            results = dict.fromkeys(ips, 'unknown')
        stuck, sockets, unmonitored = set(), {}, False
    for index, (a, p) in enumerate(peers.items(), 1):
        print('peer', index, results[a], 'ssh_stalled=', a in stuck, 'disco=', details[a].get('disco', '-'),
              'direct=', bool(p.get('CurAddr')),
              'relay=', p.get('Relay'), 'rx=', p.get('RxBytes'), 'tx=', p.get('TxBytes'),
              'handshake=', p.get('LastHandshake'))
    if mode == 'check':
        return
    record(state, cfg, local, peers, results, details, sockets, stuck, errors, unmonitored)
    if cfg.max_reports:
        incident.trim(STATE.parent / 'incidents', state, cfg.max_reports)
    if errors:
        raise SystemExit('검사 실패: ' + stage + ' ' + errors[stage])


def record(state, cfg, local, peers, results, details, sockets, stuck, errors, unmonitored):
    policy = [local, *cfg.peers, cfg.ssh_port, cfg.failures, cfg.cooldown_minutes]
    old = state.get('policy')
    if old != policy:
        if not old or old[1:] != policy[1:] or old[0] is not None:
            state.update(count=0, history=[])
            for key in ('pending', 'observing', 'retry', 'retry_after_success'):
                state.pop(key, None)
        state['policy'] = policy
        state.pop('last_check_ok', None)
    # Counts from older versions did not require a live DISCO response.
    if 'attempts' not in state:
        state['count'] = 0
    now = int(time.time())
    if not errors and 'unknown' not in results.values() and all(d.get('disco') != 'unknown' for d in details.values()):
        state['last_check_ok'] = now
    current = incident.sample(now, peers, results, sockets)
    for row, info in zip(current['peers'], details.values()):
        row.update(info)
    current['errors'] = errors.copy()
    current['other_ssh'] = unmonitored
    history = state.setdefault('history', [])
    incident.telemetry(run, current, history[-1] if history else {})
    folder = STATE.parent / 'incidents'
    following = bool(state.get('pending'))
    if errors or following or state.get('observing') or stuck or set(results.values()) & {'timeout', 'unknown'}:
        incident.connectivity(run, current, cfg)
    incident.follow_up(folder, state, current)
    state['history'] = (history + [current])[-15:]
    # Preserve raw TSMP in reports. Only a fresh DISCO pong qualifies a timeout.
    decisions = dict.fromkeys(cfg.peers, 'unknown') if errors else dict(results)
    for addr, result in results.items():
        if result == 'timeout' and (unmonitored or details[addr].get('disco') != 'ok'):
            decisions[addr] = 'unknown'
    restart = evaluate(state, decisions, stuck, now, cfg.failures, cfg.cooldown_minutes)
    if restart or not following:
        observation = incident.observe(folder, state, current, now, restart, cfg, run, peers)
    if restart:
        # Diagnostics may take several seconds. Start the limits at dispatch.
        state['last'] = state['attempts'][-1] = int(time.time())
    persist(state)
    reason = state['reason'].split('-')[0] or '-'
    print('reason=', reason, 'count=', state['count'], 'locked=', state.get('locked', False),
          'attempts_1h=', len(state['attempts']), flush=True)
    if restart:
        attempt(state, *observation)


if __name__ == '__main__':
    try:
        if len(sys.argv) == 3 and sys.argv[1] in ('validate', 'check'):
            main(sys.argv[1], load_config(Path(sys.argv[2])))
        elif len(sys.argv) == 1 and Path.cwd() == Path('/var/lib/tailscale-recovery'):
            main('timer', load_config(CONFIG))
        else:
            raise SystemExit('run.sh를 사용하세요.')
    except (configparser.Error, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        sys.exit('진단 또는 실행 실패. IP와 서비스 상태를 확인하세요. ' + type(exc).__name__)
