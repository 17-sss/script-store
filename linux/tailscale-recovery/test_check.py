import contextlib
import ipaddress
import io
import json
import tempfile
import unittest
from pathlib import Path
from subprocess import CalledProcessError, CompletedProcess, TimeoutExpired
from unittest.mock import patch

import check as c

LOCAL, M, P, OTHER = (str(ipaddress.IPv4Address(i)) for i in range(1, 5))
SOCKET = f'ESTAB 0 6460 {LOCAL}:22 {M}:51484\n    cubic lastack:4652035 retrans:1/23'


def fake_telemetry(run, current, previous):
    current["node_packets"] = {}


class Recovery(unittest.TestCase):
    def test_socket(self):
        self.assertEqual(c.stalled(SOCKET, LOCAL, [M]), {M})
        for sample in (SOCKET.replace('1/23', '0/23'), SOCKET.replace('4652035', '1500'),
                       SOCKET.replace('6460', '0'), SOCKET.replace(M, P)):
            self.assertFalse(c.stalled(sample, LOCAL, [M]))

    def test_mapped_socket(self):
        mapped = SOCKET.replace(LOCAL, f'[::ffff:{LOCAL}]').replace(M, f'[::ffff:{M}]')
        self.assertEqual(c.stalled(mapped, LOCAL, [M]), {M})
        self.assertFalse(c.stalled(mapped.replace('::ffff:', '2001:db8::'), LOCAL, [M]))

    def test_handshake_precision(self):
        for fraction in ('1', '1234', '123456789'):
            stamp = '2026-12-28T05:06:07.' + fraction + '+09:00'
            row = c.incident.sample(1, {M: {'LastHandshake': stamp}}, {M: 'ok'}, {})['peers'][0]
            self.assertEqual(row['last_handshake'], stamp[:20] + fraction[:6].ljust(6, '0') + '+09:00')

    def test_probe_classification(self):
        for code, out, err, expected in (
                (1, f'ping "{M}" timed out\n', 'no reply\n', 'timeout'),
                (1, f'ping "{P}" timed out', 'no reply', 'unknown'),
                (1, '', 'no reply', 'unknown'),
                (1, '', 'local daemon request timed out', 'unknown'),
                (1, f'ping "{M}" timed out', 'unexpected', 'unknown'),
                (0, 'not a pong', '', 'unknown'),
                (0, 'pong from example (address) via TSMP in 1.23s', '', 'ok')):
            with patch.object(c, 'run', return_value=CompletedProcess([], code, out, err)):
                info = {}
                self.assertEqual(c.probe(M, info), expected)
                if expected == 'ok':
                    self.assertEqual(info, {'latency_ms': 1230})
        with patch.object(c, 'run', side_effect=TimeoutExpired('private', 6)):
            info = {}
            self.assertEqual(c.probe(M, info), 'unknown')
            self.assertEqual(info, {'error': 'TimeoutExpired'})

    def test_telemetry_and_counter_reset(self):
        def read(value, pid, previous):
            current = {}
            metrics = 'tailscaled_inbound_packets_total{path="derp"} ' + str(value)
            daemon = f'MainPID={pid}\nExecMainStartTimestampMonotonic=123'
            outputs = [CompletedProcess([], 0, x) for x in (metrics, daemon)]
            c.incident.telemetry(unittest.mock.Mock(side_effect=outputs), current, previous)
            return current
        old = read(8, 1, {})
        self.assertEqual(read(13, 1, old)['packet_delta'], {'inbound_derp': 5})
        self.assertEqual(read(1, 1, old)['packet_delta'], {})
        self.assertNotIn('packet_delta', read(10, 2, old))
        self.assertNotIn('packet_delta', read(10, 1, dict(old, boot_at='earlier')))

    def test_example_defaults_and_old_config(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'test.ini'
            template = Path(__file__).with_name('settings.ini.example').read_text()
            path.write_text(template.replace('peers =', 'peers = ' + M))
            self.assertEqual(c.load_config(path), c.Settings((M,)))
            path.write_text(f'[monitor]\npeers={M}\ncheck_gateway=yes\nheadscale_host=control.example')
            cfg = c.load_config(path)
            self.assertTrue(cfg.check_gateway)
            self.assertEqual(cfg.headscale_host, 'control.example')

    def test_optional_connections(self):
        cfg = c.Settings((M,), check_gateway=True, headscale_host='private.example')
        outputs = [CompletedProcess([], 0, 'default via 192.0.2.1 dev test'),
                   CompletedProcess([], 1, 'private'), CompletedProcess([], 0, '403')]
        run = unittest.mock.Mock(side_effect=outputs)
        current = {'errors': {}}
        c.incident.connectivity(run, current, c.Settings((M,)))
        run.assert_not_called()
        c.incident.connectivity(run, current, cfg)
        self.assertEqual(current, {'errors': {'gateway': 'CalledProcessError_1'},
                                   'gateway_ping': False, 'headscale_http': 403})

    @contextlib.contextmanager
    def timer(self, cfg, rc=0):
        calls = []
        def fake(*args, **kwargs):
            if args[0] == 'ss':
                return CompletedProcess(args, 0, SOCKET)
            if args[:2] == ('systemctl', 'try-restart'):
                calls.append(args)
                return CompletedProcess(args, rc)
            raise AssertionError(args)

        def tick(t, *responses):
            with patch.object(c.time, 'time', return_value=t), patch.object(c, 'probe', side_effect=responses):
                c.main('timer', cfg)

        peers = {ip: {'Online': True} for ip in cfg.peers}
        with tempfile.TemporaryDirectory() as d, patch.object(c, 'STATE', Path(d)/'state.json'), \
                patch.object(c, 'disco_probe', return_value='ok'), \
                patch.object(c, 'run', fake), patch.object(c, 'snapshot', return_value=(LOCAL, peers)), \
                patch.object(c.incident, 'telemetry', fake_telemetry), \
                patch.object(c.incident, 'collect', return_value={'journal': None}), \
                contextlib.redirect_stdout(io.StringIO()):
            yield tick, Path(d)/'incidents', calls

    def test_partial_failure_recovers_without_restart(self):
        with self.timer(c.Settings((M, P))) as (tick, folder, calls):
            for n in range(20):
                tick(5000+n*60, 'timeout', 'ok')
            with patch.object(c, 'run', return_value=CompletedProcess([], 0, '')):
                tick(6200, 'ok', 'ok')
            self.assertEqual(len(list(folder.glob('*.json'))), 1)
            report = json.loads((folder/'5000.json').read_text())
            self.assertEqual(report['restart'], 'not_requested')
            self.assertEqual(report['affected'], [1])
            self.assertEqual(report['recovered_at'], c.incident.utc(6200))
            self.assertEqual(len(report['after']), 15)
            self.assertNotIn('observing', json.loads(c.STATE.read_text()))
            self.assertFalse(calls)

    def test_failed_snapshot_resets_streak_and_is_recorded(self):
        with self.timer(c.Settings((M,), failures=2)) as (tick, folder, calls):
            tick(5000, 'timeout')
            with patch.object(c, 'snapshot', side_effect=TimeoutExpired('private', 5)), self.assertRaises(SystemExit):
                tick(5060)
            tick(5120, 'timeout')
            self.assertFalse(calls)
            tick(5180, 'timeout')
            self.assertEqual(len(calls), 1)
            with patch.object(c, 'snapshot', side_effect=OSError('private')), self.assertRaises(SystemExit):
                tick(5240)
            raw = (folder/'5000.json').read_text()
            self.assertNotIn('private', raw)
            report = json.loads(raw)
            self.assertEqual(report['before'][1]['errors'], {'status': 'TimeoutExpired'})
            self.assertEqual(report['after'][0]['errors'], {'status': 'OSError'})
            self.assertEqual(report['after'][0]['peers'][0]['tsmp'], 'unknown')

    def test_corrupt_observation_does_not_block_recovery(self):
        with self.timer(c.Settings((M,), failures=2)) as (tick, folder, calls):
            tick(5000, 'timeout')
            original = folder / '5000.json'
            doc = json.loads(original.read_text())
            doc['affected'] = [None]
            original.write_text(json.dumps(doc))
            tick(5060, 'timeout')
            self.assertEqual(len(calls), 1)
            self.assertEqual(json.loads(original.read_text()), doc)
            self.assertEqual(json.loads((folder/'5060.json').read_text())['restart'], 'command_ok')

    def test_missing_peer_map_is_not_a_timeout(self):
        data = {'BackendState': 'Running', 'Self': {'TailscaleIPs': [LOCAL]}, 'Peer': None}
        with patch.object(c, 'run', return_value=CompletedProcess([], 0, json.dumps(data))):
            self.assertRaises(SystemExit, c.snapshot, [M])

    def test_cli_error_then_normal_probe(self):
        with self.timer(c.Settings((M,))) as (tick, folder, calls):
            with patch.object(c, 'snapshot', side_effect=SystemExit('private')), self.assertRaises(SystemExit):
                tick(5000)
            with patch.object(c, 'run', return_value=CompletedProcess([], 0, '')):
                tick(5060, 'ok')
            report = json.loads((folder/'5000.json').read_text())
            self.assertEqual(report['first']['errors'], {'status': 'invalid_status'})
            self.assertEqual(report['recovered_at'], c.incident.utc(5060))
            self.assertFalse(calls)

    def test_retry_only_once_after_cooldown(self):
        with self.timer(c.Settings((M,), failures=2, cooldown_minutes=3), rc=1) as (tick, folder, calls):
            tick(5000, 'timeout')
            with self.assertRaises(CalledProcessError):
                tick(5060, 'timeout')
            tick(5120, 'timeout')
            tick(5180, 'timeout')
            self.assertEqual(len(calls), 1)
            with self.assertRaises(CalledProcessError):
                tick(5240, 'timeout')
            self.assertTrue(json.loads((folder/'5240.json').read_text())['retry'])
            for i in range(1, 10):
                tick(5240+i*60, 'timeout')
            self.assertEqual(len(calls), 2)
            self.assertTrue(json.loads(c.STATE.read_text())['locked'])
            self.assertTrue(json.loads((folder/'5600.json').read_text())['locked'])

    def test_sleep_or_power_off_is_not_a_restart_signal(self):
        for ips in ((M,), (M, P)):
            for result in ('timeout', 'unknown'):
                with self.timer(c.Settings(ips)) as (tick, folder, calls), \
                        patch.object(c, 'disco_probe', return_value=result):
                    for n in range(5):
                        tick(5000+n*60, *(['timeout'] * len(ips)))
                    self.assertFalse(calls)
                    state = json.loads(c.STATE.read_text())
                    self.assertEqual(state['count'], 0)
                    self.assertEqual(state['history'][-1]['peers'][0]['disco'], result)
                    self.assertEqual(json.loads((folder/'5000.json').read_text())['restart'], 'not_requested')

    def test_disco_requires_response_from_requested_address(self):
        for addr, expected in ((M, 'ok'), (P, 'unknown')):
            pong = f'pong from test ({addr}, 123) via DERP(test) in 40ms'
            with patch.object(c, 'run', return_value=CompletedProcess([], 0, pong, '')):
                self.assertEqual(c.disco_probe(M), expected)
        with patch.object(c, 'run', side_effect=TimeoutExpired('private', 4)):
            self.assertEqual(c.disco_probe(M), 'unknown')

    def test_unmonitored_windows_session_blocks_restart(self):
        tcp = SOCKET + f'\nESTAB 0 0 [::ffff:{LOCAL}]:22 [::ffff:{P}]:45678'
        with self.timer(c.Settings((M,))) as (tick, folder, calls), \
                patch.object(c, 'run', return_value=CompletedProcess([], 0, tcp)) as run:
            for t in (5000, 5060, 5120):
                tick(t, 'timeout')
            self.assertEqual(run.call_count, 3)
            state = json.loads(c.STATE.read_text())
            self.assertTrue(state['history'][-1]['other_ssh'])
            self.assertEqual(state['count'], 0)

    def test_ssh_changes_during_final_probe_cancel_restart(self):
        for updated in ('', SOCKET + f'\nESTAB 0 0 {LOCAL}:22 {P}:45678'):
            with self.subTest(updated=updated), self.timer(c.Settings((M,))) as (tick, folder, calls):
                tick(5000, 'timeout')
                tick(5060, 'timeout')
                def inspect(*args, **kwargs):
                    self.assertEqual(args[0], 'ss')
                    return CompletedProcess(args, 0, updated if disco.called else SOCKET)
                with patch.object(c, 'disco_probe', return_value='ok') as disco, \
                        patch.object(c, 'run', side_effect=inspect):
                    tick(5120, 'timeout')
                state = json.loads(c.STATE.read_text())
                self.assertEqual(state['count'], 0)
                self.assertEqual(state['attempts'], [])
                self.assertFalse(calls)

    def test_socket_inspection_failure_blocks_multi_peer_recovery(self):
        with self.timer(c.Settings((M, P))) as (tick, folder, calls):
            for t in (5000, 5060):
                tick(t, 'timeout', 'timeout')
            with patch.object(c, 'run', side_effect=OSError()), self.assertRaises(SystemExit):
                tick(5120, 'timeout', 'timeout')
            state = json.loads(c.STATE.read_text())
            self.assertEqual(state['count'], 0)
            self.assertEqual(state['last_check_ok'], 5060)
            self.assertEqual(state['history'][-1]['errors'], {'ss': 'OSError'})
            self.assertFalse(calls)

    def test_offline_pc_does_not_block_awake_stalled_peer(self):
        peers = {P: {'Online': False}, M: {'Online': True}}
        with self.timer(c.Settings((P, M))) as (tick, folder, calls), \
                patch.object(c, 'snapshot', return_value=(LOCAL, peers)), \
                patch.object(c, 'disco_probe', return_value='ok') as disco:
            for t in (5000, 5060, 5120):
                tick(t, 'timeout')
            self.assertEqual(len(calls), 1)
            self.assertEqual([call.args for call in disco.call_args_list], [(M,)] * 3)
            report = json.loads((folder/'5000.json').read_text())
            self.assertEqual(report['first']['peers'][0]['tsmp'], 'offline')
            self.assertEqual(report['first']['peers'][1]['disco'], 'ok')

    def test_upgrade_does_not_reuse_unverified_timeouts(self):
        with self.timer(c.Settings((M,))) as (tick, folder, calls):
            c.STATE.write_text(json.dumps({'policy': [LOCAL, M, 22, 3, 30],
                                           'count': 2, 'at': 4940, 'reason': 'ssh-' + M}))
            tick(5000, 'timeout')
            self.assertFalse(calls)
            self.assertEqual(json.loads(c.STATE.read_text())['count'], 1)

    def test_sleep_interrupts_failure_streak(self):
        with self.timer(c.Settings((M,))) as (tick, folder, calls):
            tick(5000, 'timeout')
            tick(5060, 'timeout')
            with patch.object(c, 'disco_probe', return_value='timeout'):
                tick(5120, 'timeout')
            tick(5180, 'timeout')
            tick(5240, 'timeout')
            self.assertFalse(calls)
            tick(5300, 'timeout')
            self.assertEqual(len(calls), 1)

    def test_renewed_stall_after_missed_recovery(self):
        # Relative times and synthetic counters matching the observed outage.
        with self.timer(c.Settings((M,))) as (tick, folder, calls):
            for t in (5000, 5062, 5124, 5186, 5248, 5310, 5372):
                tick(t, 'timeout')
            self.assertEqual(len(calls), 1)
            with patch.object(c, 'snapshot', return_value=(LOCAL, {M: {'Online': False}})):
                tick(7000)
            peer = {'Online': True, 'RxBytes': 125, 'LastHandshake': c.incident.utc(8651)}
            with patch.object(c, 'snapshot', return_value=(LOCAL, {M: peer})):
                for t in (8708, 8769, 8831, 8893, 8955, 9017, 13000, 13060, 13120):
                    peer['TxBytes'] = t
                    with patch.object(c, 'stalled', return_value={M} if t >= 8831 else set()):
                        tick(t, 'timeout')
                    self.assertEqual(len(calls), 1 if t < 8955 else 2)
            report = json.loads((folder/'8708.json').read_text())
            self.assertEqual(report['retry_reason'], 'renewed_ssh_stall')
            self.assertEqual(report['triggered_at'], c.incident.utc(8955))
            tick(13180, 'ok')
            self.assertFalse(json.loads(c.STATE.read_text())['locked'])

    def test_renewed_stall_requires_fresh_one_way_traffic(self):
        row = {'RxBytes': 7, 'TxBytes': 9, 'last_handshake': c.incident.utc(5050)}
        def allowed(now=6800, **changes):
            current = dict(row, TxBytes=10)
            current.update(changes)
            history = [{'peers': [row]}, {'peers': [current]}]
            return c.renewed_stall({'retry_after_success': 5000, 'history': history}, now, 1, 0)
        self.assertTrue(allowed())
        self.assertFalse(allowed(6799))
        self.assertFalse(allowed(RxBytes=8))
        self.assertFalse(allowed(TxBytes=9))
        self.assertFalse(allowed(last_handshake=c.incident.utc(6800)))
        row['last_handshake'] = c.incident.utc(4999)
        self.assertFalse(allowed())
        del row['last_handshake']
        self.assertFalse(allowed())

    def test_rolling_hour_limit_survives_healthy_checks(self):
        state = {}
        def tick(t, result='timeout'):
            return c.evaluate(state, {M: result}, {M}, t, 2, 1)
        for t in (5000, 5180):
            self.assertFalse(tick(t))
            self.assertTrue(tick(t+60))
            tick(t+120, 'ok')
        self.assertFalse(tick(5360))
        self.assertFalse(tick(5420))
        self.assertFalse(tick(8600))
        self.assertTrue(tick(8660))

    def test_guard(self):
        for reply in ('offline', 'unknown', 'ok', 'timeout'):
            state = {}
            for n in range(5):
                self.assertFalse(c.evaluate(state, {M: reply}, set(), 5000+n*60))
                self.assertFalse(c.evaluate({}, {M: 'timeout', P: 'ok'}, {M}, 5000+n*60))
            self.assertEqual(state['count'], 0)

    def test_dual_and_lock(self):
        state = {}
        def fail(t):
            return c.evaluate(state, {M: 'timeout', P: 'timeout'}, set(), t)
        self.assertEqual([fail(t) for t in (4000,4060,4400,4460,4520)], [False]*4+[True])
        self.assertFalse(any(fail(t) for t in (6400,6460,6520)))
        c.evaluate(state, {M:'ok'}, set(), 6580)
        self.assertTrue(any(fail(t) for t in (6640,6700,6760)))

    def test_cooldown(self):
        state = {'last':4000}
        for t in (4100,4160,4220,4280):
            self.assertFalse(c.evaluate(state, {M:'timeout'}, {M}, t))

    def test_config(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / 'test.ini'
            for value in ('', M + ',' + M, 'bad', M + ',',
                          M + '\nssh_port = 0', M + '\nfailures = 1',
                          M + '\ncooldown_minutes = 0', M + '\nextra = 1',
                          M + '\ncheck_gateway = maybe', M + '\nheadscale_host = https://bad/path',
                          M + '\nheadscale_host = private@host', M + '\nheadscale_host = host..test'):
                path.write_text('[monitor]\npeers=' + value)
                self.assertRaises(SystemExit, c.load_config, path)
            path.write_text(f'[monitor]\npeers={M}, {P}\nssh_port=2222\nfailures=4\ncooldown_minutes=10')
            cfg = c.load_config(path)
            self.assertEqual(cfg, c.Settings((M, P), 2222, 4, 10))
            self.assertEqual(c.stalled(SOCKET.replace(':22 ', ':2222 '), LOCAL, cfg.peers, cfg.ssh_port), {M})
            path.write_text(f'[monitor]\npeers={M}')
            self.assertEqual(c.load_config(path), c.Settings((M,)))

    def test_multiple_peers(self):
        results = {a: 'timeout' for a in (M, P, OTHER)}
        state = {'last': 4700}
        self.assertEqual([c.evaluate(state, results, set(), t, 4, 5)
                          for t in (5000,5060,5120,5180)], [False, False, False, True])
        for status in ('ok', 'offline', 'unknown'):
            state = {}
            results[P] = status
            self.assertFalse(any(c.evaluate(state, results, set(), t) for t in (5000,5060,5120)))

    def test_local_address_from_status(self):
        for addr in (LOCAL, OTHER):
            status = {'BackendState': 'Running', 'Self': {'TailscaleIPs': [str(ipaddress.IPv6Address(1)), addr]},
                      'Peer': {'test': {'TailscaleIPs': [M]}}}
            with patch.object(c, 'run', return_value=CompletedProcess([], 0, json.dumps(status))):
                self.assertEqual(c.snapshot([M])[0], addr)
                self.assertRaises(SystemExit, c.snapshot, [addr])
                self.assertRaises(SystemExit, c.snapshot, [P])

    def test_redaction(self):
        peer = {'PublicKey': 'nodekey:' + '00'*32, 'CurAddr': M, 'Relay': 'https://secret',
                'RxBytes': 5, 'LastHandshake': 'secret', 'HostName': 'secret'}
        raw = ('2026-12-28T09:34:09+0000 daemon: derp-7 does not know about peer [AAAAA] secret\n'
               '2026-12-28T09:34:10+0000 daemon: peer [BBBBB] disco key changed from secret\n')
        events = c.incident.journal(raw, {M: peer})['events']
        self.assertEqual([row['peer'] for row in events], [1, 'other'])
        self.assertEqual(events[0]['region'], 7)
        data = json.dumps([events, c.incident.sample(5000, {M: peer}, {M: 'ok'}, {})])
        for value in ('secret', M, 'AAAAA', 'BBBBB', 'nodekey'):
            self.assertNotIn(value, data)

    def test_missing_diagnostics(self):
        with patch.object(c.incident, 'network', return_value={}):
            fields = c.incident.collect(unittest.mock.Mock(side_effect=OSError()), {})
        self.assertIsNone(fields['journal'])
        self.assertIn('journal', fields['errors'])

    def test_restart_failure_and_transient_report_error(self):
        for error, expected in [(CalledProcessError(1, 'systemctl'), 'command_failed'),
                                (TimeoutExpired('systemctl', 22), 'command_timeout')]:
            with self.subTest(expected), tempfile.TemporaryDirectory() as d, \
                    patch.object(c, 'STATE', Path(d) / 'state.json'), \
                    patch.object(c, 'snapshot', return_value=(LOCAL, {M: {'Online': True}})), \
                    patch.object(c, 'disco_probe', return_value='ok'), \
                    patch.object(c, 'probe', return_value='timeout'), \
                    patch.object(c.incident, 'collect', return_value={}), \
                    patch.object(c.incident, 'telemetry', fake_telemetry), \
                    patch.object(c, 'run') as run, contextlib.redirect_stdout(io.StringIO()):
                cfg = c.Settings((M,), failures=2)
                tcp = CompletedProcess(['ss'], 0, SOCKET, '')
                failure = CompletedProcess(['systemctl'], 1) if expected == 'command_failed' else error
                run.side_effect = [tcp, tcp, failure, tcp]
                with patch.object(c.time, 'time', return_value=5000):
                    c.main('timer', cfg)
                path = Path(d) / 'incidents' / '5000.json'
                with patch.object(c.time, 'time', return_value=5060), \
                        patch.object(c.incident.os, 'fsync', side_effect=[OSError(), None]):
                    with self.assertRaises(type(error)):
                        c.main('timer', cfg)
                self.assertTrue(path.exists())
                with patch.object(c.time, 'time', return_value=5120):
                    c.main('timer', cfg)
                report = json.loads(path.read_text())
                self.assertEqual(report['restart'], expected)
                self.assertEqual(report['after'][0]['peers'][0]['tsmp'], 'timeout')
                state = json.loads(c.STATE.read_text())
                self.assertTrue(state['locked'])
                self.assertEqual('retry' in state, expected == 'command_failed')

    def test_end_to_end_without_optional_tools(self):
        calls = []
        def fake(*args, **kwargs):
            if args[:2] == ('tailscale', 'status'):
                status = {'BackendState': 'Running', 'Self': {'TailscaleIPs': [LOCAL]},
                          'Peer': {ip: {'Online': True, 'TailscaleIPs': [ip],
                                       'HostName': 'private'} for ip in (M, P)}}
                return CompletedProcess(args, 0, json.dumps(status))
            if args[0] == 'ss':
                return CompletedProcess(args, 0, '')
            if args[:2] == ('tailscale', 'ping'):
                if '--tsmp' not in args:
                    return CompletedProcess(args, 0, f'pong from test ({args[-1]}) via DERP(test) in 10ms', '')
                return CompletedProcess(args, 1, f'ping "{args[-1]}" timed out', 'no reply')
            if args[:2] == ('systemctl', 'try-restart'):
                calls.append(args)
                return CompletedProcess(args, 0)
            raise FileNotFoundError('private failure')
        cfg = c.Settings((M, P), failures=2, check_gateway=True, headscale_host='private.example')
        with tempfile.TemporaryDirectory() as d, patch.object(c, 'STATE', Path(d)/'state.json'), \
                patch.object(c, 'run', fake), contextlib.redirect_stdout(io.StringIO()):
            for t in (5000, 5060):
                with patch.object(c.time, 'time', return_value=t):
                    c.main('timer', cfg)
            raw = (Path(d)/'incidents'/'5000.json').read_text()
            for token in (M, P, LOCAL, 'private', 'no reply'):
                self.assertNotIn(token, raw)
            report = json.loads(raw)
            self.assertEqual(report['restart'], 'command_ok')
            self.assertEqual(len(calls), 1)
            self.assertEqual(set(report['errors']), {'journal', 'version'})
            self.assertEqual(set(report['first']['errors']), {'route', 'headscale', 'daemon', 'metrics'})

    def test_mock_timer(self):
        calls = []
        def fake(*args, **kwargs):
            calls.append(args)
            if args[0] == 'ss':
                return CompletedProcess(args, 0, SOCKET, '')
            if args[0] == 'tailscale':
                if '--tsmp' not in args:
                    return CompletedProcess(args, 0, f'pong from test ({args[-1]}) via DERP(test) in 10ms', '')
                return CompletedProcess(args, 1, f'ping "{M}" timed out', 'no reply')
            if args[0] == 'systemctl':
                before = json.loads(report.read_text())
                self.assertEqual(before['restart'], 'planned')
                self.assertEqual(len(before['before']), 3)
                stall = before['before'][-1]['peers'][0]['ssh_stalls'][0]
                self.assertEqual(stall['send_q_bytes'], 6460)
                self.assertEqual(stall['retrans_total'], 23)
            return CompletedProcess(args, 0)
        with tempfile.TemporaryDirectory() as d, patch.object(c, 'STATE', Path(d)/'state.json'), \
                patch.object(c, 'snapshot', return_value=(LOCAL, {M: {'Online': True}})), \
                patch.object(c.incident, 'telemetry', fake_telemetry), \
                patch.object(c, 'run', fake), contextlib.redirect_stdout(io.StringIO()):
            report = Path(d) / 'incidents' / '5000.json'
            c.main('check', c.Settings((M,)))
            self.assertFalse(c.STATE.exists())
            for i in range(7):
                with patch.object(c.time, 'time', return_value=5000+i*60):
                    c.main('timer', c.Settings((M,)))
            self.assertEqual(report.stat().st_mode & 0o777, 0o600)
            self.assertEqual(json.loads(report.read_text())['restart'], 'command_ok')
            with patch.object(c.time, 'time', return_value=5420), patch.object(c, 'probe', return_value='ok'):
                c.main('timer', c.Settings((M,)))
            after = json.loads(report.read_text())['after']
            self.assertEqual(len(after), 5)
            self.assertEqual(after[-1]['peers'][0]['tsmp'], 'ok')
            self.assertNotIn('pending', json.loads(c.STATE.read_text()))
            self.assertEqual([a for a in calls if a[0]=='systemctl'],
                             [('systemctl','try-restart','tailscaled.service')])


if __name__ == '__main__':
    unittest.main()
