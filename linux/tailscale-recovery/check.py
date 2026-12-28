"""시스템 서비스에서 인자 없이 실행할 때만 복구한다."""
import configparser
from dataclasses import dataclass
import ipaddress
import json
from pathlib import Path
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


def load_config(path):
    ini = configparser.ConfigParser(interpolation=None)
    with path.open(encoding='utf-8') as source:
        ini.read_file(source)
    if ini.sections() != ['monitor'] or ini.defaults():
        raise SystemExit('[monitor] 섹션 하나만 사용하세요.')
    section = ini['monitor']
    if set(section) - {'peers', 'ssh_port', 'failures', 'cooldown_minutes'}:
        raise SystemExit('지원하지 않는 설정이 있습니다. settings.ini.example을 확인하세요.')
    ips = tuple(a.strip() for a in section.get('peers', '').split(','))
    if not 1 <= len(ips) <= 4 or len(set(ips)) != len(ips) or not all(ips):
        raise SystemExit('peers에 중복 없는 상대 IPv4 주소 1~4개를 입력하세요.')
    try:
        for ip in ips:
            if str(ipaddress.IPv4Address(ip)) != ip:
                raise ValueError
        cfg = Settings(ips, section.getint('ssh_port', 22), section.getint('failures', 3),
                       section.getint('cooldown_minutes', 30))
    except ValueError:
        raise SystemExit('peers의 IPv4 형식과 숫자 설정을 확인하세요.')
    if not (1 <= cfg.ssh_port <= 65535 and cfg.failures >= 2 and cfg.cooldown_minutes >= 1):
        raise SystemExit('ssh_port는 1~65535, failures는 2 이상, cooldown_minutes는 1 이상입니다.')
    return cfg


def snapshot(ips):
    result = run('tailscale', 'status', '--json')
    result.check_returncode()
    data = json.loads(result.stdout)
    local = next((a for a in data['Self']['TailscaleIPs'] if ':' not in a), None)
    if not local or local in ips or data['BackendState'] != 'Running':
        raise SystemExit('로컬 IPv4 또는 대상 설정 오류이거나 Tailscale 실행 상태가 아닙니다. 복구 생략')
    peers = {a: p for p in data['Peer'].values() for a in p['TailscaleIPs']}
    if any(a not in peers for a in ips):
        raise SystemExit('대상 IP를 현재 Tailscale 목록에서 찾지 못했습니다. 복구 생략')
    return local, {a: peers[a] for a in ips}


def stalled(output, local, ips, port=22, evidence=None):
    # ss -i prints TCP details on the line after each socket.
    remote = None
    found = set()
    for line in output.splitlines():
        cols = line.split()
        if len(cols) >= 5 and cols[0] == 'ESTAB':
            addr = cols[4].rsplit(':', 1)[0]
            send_q = cols[2]
            remote = addr if (cols[3] == f'{local}:{port}' and addr in ips and int(cols[2]) > 0) else None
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


def probe(addr):
    r = run('tailscale', 'ping', '--tsmp', '--c=1', '--timeout=3s', addr, timeout=6)
    if r.returncode == 0 and 'pong' in r.stdout.lower():
        return 'ok'
    if any(t in (r.stdout + r.stderr).lower() for t in ('timed out', 'no reply')):
        return 'timeout'
    return 'unknown'


def evaluate(state, results, stuck, now, failures=3, cooldown_minutes=30):
    # Never count missed timer intervals, offline clients or CLI errors as outages.
    if 'ok' in results.values():
        state['locked'] = False
    failed = {a for a, result in results.items() if result == 'timeout'}
    reason = ''
    if len(failed) == len(results) >= 2:
        reason = 'all'
    elif failed & stuck and set(results.values()) <= {'timeout', 'offline'}:
        reason = 'ssh-' + sorted(failed & stuck)[0]
    consecutive = (state.get('reason') == reason and 40 <= now - state.get('at', 0) <= 100)
    count = (state.get('count', 0) + 1 if consecutive else 1) if reason else 0
    state.update(reason=reason, at=now, count=count)
    if count < failures or state.get('locked') or now - state.get('last', 0) < cooldown_minutes * 60:
        return False
    state.update(locked=True, last=now, count=0)
    return True


def main(mode, cfg):
    ips = cfg.peers
    local, peers = snapshot(ips)
    if mode == 'validate':
        print('감시 대상', len(ips), '대')
        return
    tcp = run('ss', '-Htin', f'sport = :{cfg.ssh_port}')
    tcp.check_returncode()
    sockets = {}
    stuck = stalled(tcp.stdout, local, ips, cfg.ssh_port, sockets)
    results = {a: probe(a) if peers[a].get('Online') is True else 'offline' for a in ips}
    for a, p in peers.items():
        print('peer', ips.index(a) + 1, results[a], 'ssh_stalled=', a in stuck, 'direct=', bool(p.get('CurAddr')),
              'relay=', p.get('Relay'), 'rx=', p.get('RxBytes'), 'tx=', p.get('TxBytes'),
              'handshake=', p.get('LastHandshake'))
    if mode == 'check':
        return
    state = json.loads(STATE.read_text()) if STATE.exists() else {}
    policy = [local, *ips, cfg.ssh_port, cfg.failures, cfg.cooldown_minutes]
    if state.get('policy') != policy:
        state.update(policy=policy, count=0, history=[])
        state.pop('pending', None)
    now = int(time.time())
    current = incident.sample(now, peers, results, sockets)
    folder = STATE.parent / 'incidents'
    incident.follow_up(folder, state, current)
    state['history'] = (state.get('history', []) + [current])[-15:]
    restart = evaluate(state, results, stuck, now, cfg.failures, cfg.cooldown_minutes)
    reason = state['reason'].split('-')[0] or '-'
    if restart:
        path = folder / f'{now}.json'
        report = {'schema': 1, 'triggered_at': current['at'], 'reason': reason,
                  'threshold': cfg.failures, 'before': state['history'], 'after': [],
                  'restart': 'planned'}
        report.update(incident.collect(run, peers))
        # The final write can still succeed if the pre-restart write fails.
        state['pending'] = path.name
        if incident.save(path, report):
            print('incident', path.name, flush=True)
    tmp = STATE.with_suffix('.tmp')
    tmp.write_text(json.dumps(state))
    tmp.replace(STATE)
    print('reason=', reason, 'count=', state['count'], 'locked=', state.get('locked', False), flush=True)
    if restart:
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
            report['command_finished_at'] = incident.utc(time.time())
            incident.save(path, report)
            print('restart:', report['restart'], flush=True)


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
