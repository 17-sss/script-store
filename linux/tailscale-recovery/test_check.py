import contextlib
import ipaddress
import io
import json
import tempfile
import unittest
from pathlib import Path
from subprocess import CompletedProcess
from unittest.mock import patch

import check as c

LOCAL, M, P, OTHER = (str(ipaddress.IPv4Address(i)) for i in range(1, 5))
SOCKET = f'ESTAB 0 6460 {LOCAL}:22 {M}:51484\n    cubic lastack:4652035 retrans:1/23'


class Recovery(unittest.TestCase):
    def test_socket(self):
        self.assertEqual(c.stalled(SOCKET, LOCAL, [M]), {M})
        for sample in (SOCKET.replace('1/23', '0/23'), SOCKET.replace('4652035', '1500'),
                       SOCKET.replace('6460', '0'), SOCKET.replace(M, P)):
            self.assertFalse(c.stalled(sample, LOCAL, [M]))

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
                          M + '\ncooldown_minutes = 0', M + '\nextra = 1'):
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

    def test_mock_timer(self):
        calls = []
        def fake(*args, **kwargs):
            calls.append(args)
            if args[0] == 'ss':
                return CompletedProcess(args, 0, SOCKET, '')
            if args[0] == 'tailscale':
                return CompletedProcess(args, 1, '', 'no reply')
            return CompletedProcess(args, 0)
        with tempfile.TemporaryDirectory() as d, patch.object(c, 'STATE', Path(d)/'state.json'), \
                patch.object(c, 'snapshot', return_value=(LOCAL, {M: {'Online': True}})), \
                patch.object(c, 'run', fake), contextlib.redirect_stdout(io.StringIO()):
            c.main('check', c.Settings((M,)))
            self.assertFalse(c.STATE.exists())
            for i in range(7):
                with patch.object(c.time, 'time', return_value=5000+i*60):
                    c.main('timer', c.Settings((M,)))
            self.assertEqual([a for a in calls if a[0]=='systemctl'],
                             [('systemctl','try-restart','tailscaled.service')])


if __name__ == '__main__':
    unittest.main()
