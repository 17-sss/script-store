"""Local, allowlisted evidence only. Never serialize raw CLI or journal output."""
import base64
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import subprocess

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
                row['last_handshake'] = datetime.fromisoformat(handshake.replace('Z', '+00:00')).isoformat()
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


def collect(run, peers):
    fields = {}
    fields['network'] = network()
    commands = {
        'journal': (('journalctl', '-q', '-b', '-u', 'tailscaled.service', '--since=-15min',
                     '--utc', '-n', '1000', '-o', 'short-iso', '--no-pager'), lambda raw: journal(raw, peers)),
        'node_packets': (('tailscale', 'metrics', 'print'), counters),
        'version': (('tailscale', 'version'), lambda raw: re.match(r'\d+\.\d+\.\d+', raw)[0]),
    }
    for key, (args, parse) in commands.items():
        try:
            result = run(*args, timeout=2)
            result.check_returncode()
            fields[key] = parse(result.stdout or '')
        except (OSError, subprocess.SubprocessError, ValueError, TypeError):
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


def follow_up(folder, state, current):
    pending = state.get('pending')
    if not pending or not re.fullmatch(r'\d+\.json', pending):
        return
    path = folder / pending
    try:
        report = json.loads(path.read_text())
        report['after'].append(current)
        if save(path, report) and (len(report['after']) >= 5 or
                                   all(p['tsmp'] == 'ok' for p in current['peers'])):
            state.pop('pending', None)
    except (OSError, KeyError, ValueError, TypeError) as exc:
        print('incident read failed:', type(exc).__name__, flush=True)
        state.pop('pending', None)
