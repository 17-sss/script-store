"""Local, allowlisted evidence only. Never serialize raw CLI or journal output."""
import base64
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import time

EVENTS = {
    'does not know about peer': 'derp_peer_missing',
    'disco key changed': 'disco_changed',
    'endpoints changed': 'endpoints_changed',
    'LinkChange': 'link_change',
    'Rebind': 'rebind',
    'closing connection': 'connection_closing',
    'mapRoutine': 'control_map_event',
    'health(warnable': 'health_event',
    'connection reset': 'connection_reset',
    'i/o timeout': 'io_timeout',
}


def utc(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).isoformat(timespec='seconds')


def sample(now, peers, results, sockets):
    rows = []
    for index, (addr, peer) in enumerate(peers.items(), 1):
        row = dict(peer=index, tsmp=results[addr], direct=bool(peer.get('CurAddr')),
                   ssh_stalls=sockets.get(addr, []))
        for key in ('RxBytes', 'TxBytes'):
            if type(peer.get(key)) is int:
                row[key] = peer[key]
        relay = peer.get('Relay')
        if isinstance(relay, str) and re.fullmatch('[a-zA-Z0-9-]{1,12}', relay):
            row['relay_region'] = relay
        handshake = peer.get('LastHandshake')
        if isinstance(handshake, str) and not handshake.startswith('0001-'):
            try:
                # Python 3.8–3.10 accepts three or six fractional digits.
                stamp = re.sub(r'\.(\d{1,9})(?=Z|[+-]|$)',
                               lambda m: '.' + m[1][:6].ljust(6, '0'), handshake)
                row['last_handshake'] = datetime.fromisoformat(stamp.replace('Z', '+00:00')).isoformat()
            except ValueError:
                pass
        rows.append(row)
    return {'at': utc(now), 'peers': rows}


def journal(raw, peers):
    labels = {}
    for index, peer in enumerate(peers.values(), 1):
        key = str(peer.get('PublicKey', '')).split(':')[-1]
        if re.fullmatch('[a-fA-F0-9]{64}', key):
            labels[base64.b64encode(bytes.fromhex(key)).decode()[:5]] = index
    rows = []
    for line in raw.splitlines():
        stamp, _, message = line.partition(' ')
        if not re.fullmatch(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d{4}', stamp):
            continue
        event = next((name for token, name in EVENTS.items() if token in message), None)
        if re.search(r'derp-\d+ connected', message):
            event = 'derp_connected'
        if not event:
            continue
        row = {'at': stamp, 'event': event}
        peer = re.search(r'peer \[([a-zA-Z0-9/+]{5})\]', message)
        if peer:
            row['peer'] = labels.get(peer[1], 'other')
        region = re.search(r'derp-(\d{1,5})\b', message)
        if region:
            row['region'] = int(region[1])
        rows.append(row)
    return {'events': rows[-150:], 'truncated': len(rows) > 150 or len(raw.splitlines()) >= 1000}


def counters(raw):
    values = {}
    for line in raw.splitlines():
        match = re.fullmatch(r'tailscaled_(inbound|outbound)_packets_total\{path="(direct_ipv4|direct_ipv6|derp)"\} (\d+)', line)
        if match:
            values[match[1] + '_' + match[2]] = int(match[3])
    return values


def network():
    # Exclude addresses and interface names. Capture the default uplink and TUN.
    fields = {}
    try:
        routes = Path('/proc/net/route').read_text().splitlines()[1:]
        uplink = next((r.split()[0] for r in routes if r.split()[1] == '00000000'), None)
    except (OSError, IndexError):
        uplink = None
    for name, interface in [('uplink', uplink), ('tun', 'tailscale0')]:
        if not interface:
            continue
        values = {}
        for item in ('carrier', 'carrier_changes', 'mtu', 'statistics/rx_errors',
                     'statistics/tx_errors', 'statistics/rx_dropped', 'statistics/tx_dropped'):
            try:
                values[item.split('/')[-1]] = int((Path('/sys/class/net') / interface / item).read_text())
            except (ValueError, OSError):
                continue
        fields[name] = values
    return fields


def diagnostic(run, errors, key, *args, timeout=2):
    try:
        result = run(*args, timeout=timeout)
        result.check_returncode()
        return result.stdout or ''
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        errors[key] = type(exc).__name__
        if isinstance(exc, subprocess.CalledProcessError):
            errors[key] += '_' + str(exc.returncode)
        return None


def telemetry(run, current, previous):
    errors = current.setdefault('errors', {})
    raw = diagnostic(run, errors, 'metrics', 'tailscale', 'metrics', 'print')
    packets = counters(raw or '')
    current['node_packets'] = packets
    if raw is not None and not packets:
        errors['metrics'] = 'unrecognized'
    try:
        current['uptime_s'] = int(float(Path('/proc/uptime').read_text().split()[0]))
        lines = Path('/proc/stat').read_text().splitlines()
        boot = next(line.split()[1] for line in lines if line.startswith('btime '))
        current['boot_at'] = utc(int(boot))
    except (OSError, ValueError, IndexError, StopIteration, OverflowError):
        errors['uptime'] = 'unavailable'
    raw = diagnostic(run, errors, 'daemon', 'systemctl', 'show', 'tailscaled.service',
                     '-p', 'MainPID', '-p', 'ExecMainStartTimestampMonotonic')
    fields = dict(line.split('=', 1) for line in (raw or '').splitlines() if '=' in line)
    pid = fields.get('MainPID', '')
    started = fields.get('ExecMainStartTimestampMonotonic', '')
    if not (pid.isdigit() and started.isdigit() and int(pid) and int(started)):
        errors.setdefault('daemon', 'unavailable')
        return
    current['daemon_pid'] = int(pid)
    current['daemon_started_us'] = int(started)
    current['daemon_uptime_s'] = max(0, int(time.monotonic() - int(started) / 1e6))
    if current.get('boot_at') and all(current[k] == previous.get(k)
                                      for k in ('boot_at', 'daemon_pid', 'daemon_started_us')):
        old = previous.get('node_packets', {})
        current['packet_delta'] = {k: v - old[k] for k, v in packets.items()
                                   if k in old and v >= old[k]}


def connectivity(run, current, cfg):
    errors = current['errors']
    if cfg.check_gateway:
        route = diagnostic(run, errors, 'route', 'ip', '-4', 'route', 'show', 'default')
        match = re.search(r'^default via ([0-9.]+) ', route or '', re.M)
        if match:
            current['gateway_ping'] = diagnostic(run, errors, 'gateway', 'ping', '-n', '-c', '1',
                                                 '-W', '1', match[1]) is not None
        else:
            errors.setdefault('route', 'no_gateway')
    if cfg.headscale_host:
        raw = diagnostic(run, errors, 'headscale', 'curl', '-q', '-s', '-I', '-o', '/dev/null',
                         '-w', '%{http_code}', '--max-time', '2',
                         'https://' + cfg.headscale_host + '/', timeout=3)
        if raw and re.fullmatch('[1-5][0-9]{2}', raw):
            current['headscale_http'] = int(raw)
        else:
            errors.setdefault('headscale', 'no_response')


def collect(run, peers):
    fields = {'network': network(), 'errors': {}}
    commands = {
        'journal': (('journalctl', '-q', '-b', '-u', 'tailscaled.service', '--since=-15min',
                     '--utc', '-n', '1000', '-o', 'short-iso', '--no-pager'), lambda raw: journal(raw, peers)),
        'version': (('tailscale', 'version'), lambda raw: re.match(r'\d+\.\d+\.\d+', raw)[0]),
    }
    for key, (args, parse) in commands.items():
        raw = diagnostic(run, fields['errors'], key, *args)
        try:
            fields[key] = parse(raw) if raw is not None else None
        except (ValueError, TypeError, IndexError):
            fields['errors'][key] = 'unrecognized'
            fields[key] = None
    return fields


def save(path, report):
    try:
        path.parent.mkdir(mode=0o700, exist_ok=True)
        tmp = path.with_suffix('.tmp')
        with tmp.open('w', encoding='utf-8') as f:
            os.fchmod(f.fileno(), 0o600)
            json.dump(report, f, indent=2)
            f.write('\n')
            f.flush()
            os.fsync(f.fileno())
        tmp.replace(path)
        return True
    except OSError as exc:
        print('incident write failed:', type(exc).__name__, flush=True)
        return False


RESULTS = ('not_requested', 'planned', 'command_ok', 'command_failed',
           'command_error', 'command_timeout')


def read_report(path):
    doc = json.loads(path.read_text())
    if (not isinstance(doc, dict) or doc.get('schema') not in (1, 2)
            or doc.get('restart') not in RESULTS
            or not isinstance(doc.get('before'), list) or not isinstance(doc.get('after'), list)):
        raise ValueError('invalid report')
    affected = doc.get('affected', [])
    if not isinstance(affected, list) or not all(type(n) is int and 1 <= n <= 4 for n in affected):
        raise ValueError('invalid peer numbers')
    for sample in doc['before'] + doc['after']:
        if (not isinstance(sample, dict) or not isinstance(sample.get('peers'), list)
                or not all(isinstance(row, dict) for row in sample['peers'])):
            raise ValueError('invalid sample')
    return doc


def follow_up(folder, state, current):
    pending = state.get('pending')
    if not pending or not re.fullmatch(r'\d+\.json', pending):
        return
    path = folder / pending
    try:
        report = read_report(path)
        if report['restart'] == 'not_requested':
            raise ValueError('missing restart')
        report['after'].append(current)
        responded = all(p['tsmp'] == 'ok' for p in current['peers'])
        if responded:
            report['tsmp_restored_at'] = current['at']
        if save(path, report) and (len(report['after']) >= 5 or responded):
            state.pop('pending', None)
    except (OSError, KeyError, ValueError, TypeError) as exc:
        print('incident read failed:', type(exc).__name__, flush=True)
        state.pop('pending', None)


def observe(folder, state, current, now, restart, cfg, run, peers):
    """One bounded report per episode. Promote it in place if recovery is attempted."""
    rows = current['peers']
    affected = {p['peer'] for p in rows if p['tsmp'] in ('timeout', 'unknown') or p['ssh_stalls']}
    name = state.get('observing')
    check_failed = 'status' in current['errors'] or 'ss' in current['errors']
    if not (name or affected or restart or check_failed):
        return None
    report = None
    if name and re.fullmatch(r'\d+\.json', name):
        try:
            report = read_report(folder / name)
            if report['restart'] != 'not_requested' or 'affected' not in report or 'recovered_at' in report:
                report = None
        except (OSError, ValueError) as exc:
            print('observation read failed:', type(exc).__name__, flush=True)
    if report is None:
        name = f'{now}.json'
        report = {'schema': 2, 'opened_at': current['at'], 'restart': 'not_requested',
                  'first': current, 'before': state['history'], 'after': [], 'threshold': cfg.failures,
                  'reason': 'observation', 'affected': []}
    else:
        report['after'] = (report['after'] + [current])[-15:]
    # A failed snapshot cannot identify which devices were actually down.
    if not check_failed:
        report['affected'] = sorted(affected.union(report['affected']))
    report['locked'] = state.get('locked', False)
    if restart or 'journal' not in report:
        report.update(collect(run, peers))
        report['node_packets'] = current['node_packets']
    if restart:
        report.update(triggered_at=current['at'], reason=state['reason'].split('-')[0],
                      before=state['history'], after=[], restart='planned', retry=state['retried'])
        if state.get('renewed_stall'):
            report['retry_reason'] = 'renewed_ssh_stall'
            report['threshold'] = max(3, cfg.failures)
        state.pop('observing', None)
        state['pending'] = name
    elif not check_failed and not affected and set(report['affected']) <= {p['peer'] for p in rows if p['tsmp'] == 'ok'}:
        report['recovered_at'] = current['at']
    path = folder / name
    if save(path, report) and not restart:
        if 'recovered_at' in report:
            state.pop('observing', None)
        else:
            state['observing'] = name
    return path, report


def trim(folder, state, limit):
    """Opt-in retention. Leave active, unrecognized and unreadable files alone."""
    if limit <= 0 or not folder.is_dir():
        return
    protected = {state.get('pending'), state.get('observing')}
    try:
        paths = sorted((p for p in folder.iterdir() if re.fullmatch(r'[0-9]{1,18}\.json', p.name)
                        and not p.is_symlink() and p.is_file()), key=lambda p: int(p.stem), reverse=True)
        kept = 0
        for path in paths:
            if path.name in protected:
                continue
            try:
                doc = read_report(path)
                if doc['restart'] == 'planned':
                    continue
                finished = 'recovered_at' if doc['restart'] == 'not_requested' else 'triggered_at'
                if not doc.get(finished):
                    continue
                kept += 1
                if kept > limit:
                    path.unlink()
            except (ValueError, OSError) as exc:
                print('report retention skipped:', type(exc).__name__)
    except OSError as exc:
        print('report retention failed:', type(exc).__name__)
