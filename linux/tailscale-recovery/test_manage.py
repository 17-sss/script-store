import contextlib
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import check
import incident
import manage as m


class Management(unittest.TestCase):
    def setUp(self):
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        for name in ('SOURCE', 'DEST', 'UNITS', 'DATA'):
            path = root / name
            path.mkdir(mode=0o755)
            stack.enter_context(patch.object(m, name, path))
        stack.enter_context(patch.object(m, 'LOCK', root / 'lock'))
        self.output = stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
        self.err = stack.enter_context(contextlib.redirect_stderr(io.StringIO()))
        self.run = stack.enter_context(patch.object(subprocess, 'run'))
        self.props = stack.enter_context(patch.object(m, 'properties', return_value={
            'LoadState': 'loaded', 'ActiveState': 'active', 'UnitFileState': 'enabled'}))
        self.system = stack.enter_context(patch.object(m, 'system'))
        stack.enter_context(patch.object(m.shutil, 'which', return_value='/mock'))
        for name in m.FILES:
            (m.SOURCE / name).write_text('new ' + name)
            m.target(name).write_text('old ' + name)
        m.target('settings.ini').chmod(0o600)
        self.folder = m.DATA / 'incidents'
        self.folder.mkdir()

    def old_files(self):
        for name in m.FILES:
            self.assertEqual(m.target(name).read_text(), 'old ' + name)
        self.assertEqual(m.target('settings.ini').stat().st_mode & 0o777, 0o600)

    def test_install_staged(self):
        m.install()
        self.assertEqual(self.run.call_count, 2)
        for name in m.FILES:
            self.assertEqual(m.target(name).read_bytes(), (m.SOURCE / name).read_bytes())
        self.assertEqual(m.target('settings.ini').stat().st_mode & 0o777, 0o600)
        self.assertEqual([c.args[0] for c in self.system.call_args_list],
                         ['stop', 'daemon-reload', 'enable', 'is-active', 'is-enabled'])
        self.assertFalse(list(m.DEST.glob('.backup-*')))
        m.comparison()
        self.assertIn('일치', self.output.getvalue())

    def test_concurrent_change_refused(self):
        with patch.object(m.os, 'geteuid', return_value=0), m.LOCK.open('a') as lock:
            m.fcntl.flock(lock, m.fcntl.LOCK_EX)
            with self.assertRaises(BlockingIOError):
                m.main('off')
        self.system.assert_not_called()
        self.old_files()

    def test_inactive_timer_stays_inactive_on_failure(self):
        self.props.return_value['ActiveState'] = 'inactive'
        self.system.side_effect = [None, OSError('reload'), None]
        with self.assertRaises(OSError):
            m.install()
        self.old_files()
        self.assertEqual([c.args[0] for c in self.system.call_args_list],
                         ['stop', 'daemon-reload', 'daemon-reload'])

    def test_missing_dependency_stops_before_backup(self):
        with patch.object(m.shutil, 'which', return_value=None), self.assertRaises(SystemExit):
            m.install()
        self.system.assert_not_called()
        self.old_files()

    def test_preflight_failure_does_not_stop(self):
        self.run.side_effect = [None, subprocess.CalledProcessError(1, 'verify')]
        with self.assertRaises(subprocess.CalledProcessError):
            m.install()
        self.system.assert_not_called()
        self.old_files()

    def test_partial_copy_failure(self):
        real = m.replace_file
        def replace(source, dest):
            if dest.name == 'check.py':
                raise OSError('copy')
            real(source, dest)
        with patch.object(m, 'replace_file', replace), self.assertRaises(OSError):
            m.install()
        self.old_files()
        self.system.assert_any_call('start', m.TIMER)

    def test_enable_failure_disabled_and_active(self):
        self.props.return_value['UnitFileState'] = 'disabled'
        def system(*args):
            if args[0] == 'enable':
                raise subprocess.CalledProcessError(1, 'enable')
        self.system.side_effect = system
        with self.assertRaises(subprocess.CalledProcessError):
            m.install()
        self.old_files()
        self.system.assert_any_call('disable', '--now', m.TIMER)
        self.system.assert_any_call('start', m.TIMER)

    def test_first_install_rollback(self):
        self.props.return_value = {'LoadState': 'not-found'}
        for name in m.FILES:
            m.target(name).unlink()
        self.system.side_effect = [None, None, OSError('inactive'), None, None]
        with self.assertRaises(OSError):
            m.install()
        self.assertFalse(any(m.target(name).exists() for name in m.FILES))
        self.assertNotIn('start', [c.args[0] for c in self.system.call_args_list])

    def test_rollback_failure_keeps_backup(self):
        self.system.side_effect = [None, OSError('reload'), OSError('reload again')]
        with self.assertRaises(OSError):
            m.install()
        backup, = m.DEST.glob('.backup-*')
        self.assertEqual((backup / 'settings.ini').read_text(), 'old settings.ini')
        self.assertIn(str(backup), self.err.getvalue())

    def test_status_private(self):
        state = {'at': 100, 'last_check_ok': 50, 'locked': True, 'last': 80,
                 'count': 2, 'policy': ['private', 'secret', 22, 3, 30],
                 'history': [{'peers': [{'peer': 1, 'tsmp': 'timeout'}]}]}
        (m.DATA / 'state.json').write_text(json.dumps(state))
        with patch.object(m.os, 'geteuid', return_value=1):
            m.status()
            self.assertNotIn('peer 1', self.output.getvalue())
            with self.assertRaises(SystemExit):
                m.main('summary')
        with patch.object(m.os, 'geteuid', return_value=0):
            m.status()
        out = self.output.getvalue()
        for token in ('갱신 지연', '2 / 3', 'peer 1', 'timeout', '차이 있음', '잠금 켜짐'):
            self.assertIn(token, out)
        for token in ('private', 'secret'):
            self.assertNotIn(token, out)

    def report(self, number, **extra):
        doc = dict(schema=2, before=[], after=[], restart='not_requested')
        doc.update(extra)
        path = self.folder / f'{number}.json'
        path.write_text(json.dumps(doc))
        return path

    def test_lookup_and_summary(self):
        self.report(9, schema=1, restart='command_ok', after=[{'peers': [{'tsmp': 'ok'}]}])
        self.report(10, recovered_at='now')
        self.report(11, restart='command_ok')
        (self.folder / '8.json').write_text('{')
        (self.folder / '90.json').symlink_to(m.target('settings.ini'))
        m.show_report(None)
        self.assertEqual(json.loads(self.output.getvalue())['restart'], 'command_ok')
        self.output.seek(0)
        self.output.truncate()
        m.show_report('10')
        self.assertEqual(json.loads(self.output.getvalue())['recovered_at'], 'now')
        for invalid in ('../settings.ini', '8', '90', '123'):
            with self.assertRaises(SystemExit):
                m.show_report(invalid)
        m.overview(True)
        m.overview(False)
        out = self.output.getvalue()
        for text in ('읽기 실패 1건', '명령 성공 2건', '응답 확인 1건', '관찰 종료 1건'):
            self.assertIn(text, out)
        self.assertLess(out.index('11 |'), out.index('9 |'))

    def test_retention_preserves_unknown_or_unconfirmed_results(self):
        unknown = self.report(1, triggered_at='then', restart='unexpected')
        planned = self.report(2, triggered_at='then', restart='planned')
        invalid = self.report(3, triggered_at='then', restart='command_ok', affected=[None])
        self.report(4, recovered_at='now')
        incident.trim(self.folder, {}, 1)
        self.assertTrue(all(p.exists() for p in (unknown, planned, invalid)))

    def test_retention(self):
        old = self.report(1, recovered_at='then')
        pending = self.report(2, triggered_at='then', restart='command_ok')
        newest = self.report(3, recovered_at='now')
        ongoing = self.report(4)
        corrupt = self.folder / '0.json'
        corrupt.write_text('invalid')
        state = {'observing': ongoing.name, 'pending': pending.name}
        incident.trim(self.folder, state, 0)
        self.assertTrue(old.exists())
        incident.trim(self.folder, state, 1)
        self.assertFalse(old.exists())
        self.assertTrue(all(p.exists() for p in (pending, newest, ongoing, corrupt)))
        cfg = m.SOURCE / 'settings.ini'
        cfg.write_text('[monitor]\npeers=192.0.2.1\nmax_reports=-1')
        self.assertRaises(SystemExit, check.load_config, cfg)


if __name__ == '__main__':
    unittest.main()
