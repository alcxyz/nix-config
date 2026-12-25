#!/usr/bin/env python3
"""Synthetic tests of the runner state's move to its own directory (ADR-0041).

They use temporary directories and a fake systemctl, never a real runner.
"""
import getpass
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(sys.argv.pop(1)).resolve()
UNIT = 'forgejo-actions-runner.service'


class StateMigration(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.parent = self.root / 'forgejo'
        self.old = self.parent / 'runner'
        self.new = self.root / 'forgejo-actions-runner'
        self.systemctl = self.root / 'systemctl'

    def seed(self):
        (self.old / '.cache/act').mkdir(parents=True)
        (self.old / '.runner').write_text('registration')
        (self.old / '.runner-name').write_text('fixture')

    def run_script(self, state='inactive', sub='dead', status=0, account=getpass.getuser()):
        self.systemctl.write_text(
            f'#!/bin/sh\necho ActiveState={state}\necho SubState={sub}\nexit {status}\n')
        self.systemctl.chmod(0o755)
        return subprocess.run(
            ['bash', str(SCRIPT)], text=True, capture_output=True,
            env={**os.environ, 'OLD_PARENT': str(self.parent), 'NEW_STATE_DIR': str(self.new),
                 'RUNNER_ACCOUNT': account, 'RUNNER_UNIT': UNIT, 'SYSTEMCTL_BIN': str(self.systemctl)})

    def assert_moved(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.new / '.runner').read_text(), 'registration')
        self.assertTrue((self.new / '.cache/act').is_dir())
        self.assertFalse(self.old.exists())

    def assert_refused(self, result):
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn('stays in', result.stderr)
        self.assertTrue(os.path.lexists(self.old))

    def test_moves_once_for_every_stopped_state(self):
        for state, sub in (('inactive', 'dead'), ('failed', 'failed'),
                           ('activating', 'auto-restart'), ('activating', 'auto-restart-queued')):
            with self.subTest(state=state, sub=sub):
                self.setUp()
                self.seed()
                self.assert_moved(self.run_script(state, sub))
                self.assertFalse(self.parent.exists())
                self.assert_moved(self.run_script(state, sub))

    def test_an_empty_new_directory_is_replaced(self):
        self.seed()
        self.new.mkdir()
        self.assert_moved(self.run_script())

    def test_a_running_runner_keeps_its_files(self):
        self.seed()
        for state, sub in (('active', 'running'), ('activating', 'start-pre'), ('deactivating', 'stop-sigterm')):
            with self.subTest(state=state, sub=sub):
                result = self.run_script(state, sub)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue((self.old / '.runner').exists())
                self.assertFalse(self.new.exists())

    def test_nothing_to_do(self):
        self.parent.mkdir()
        self.assertEqual(self.run_script(status=1).returncode, 0)
        self.assertTrue(self.parent.exists(), 'a directory without the runner in it is not ours')

    def test_refuses_two_directories_with_files(self):
        self.seed()
        self.new.mkdir()
        (self.new / '.runner').write_text('other')
        self.assert_refused(self.run_script())
        self.assertEqual((self.new / '.runner').read_text(), 'other')
        self.assertEqual((self.old / '.runner').read_text(), 'registration')

    def test_refuses_what_is_not_a_runner(self):
        self.old.mkdir(parents=True)
        (self.old / 'app.ini').write_text('')
        self.assert_refused(self.run_script())
        self.assertFalse(self.new.exists())

    def test_half_a_registration_moves_too(self):
        # The next start registers again with either file missing, moved or not.
        for name in ('.runner', '.runner-name'):
            with self.subTest(left=name):
                self.setUp()
                self.old.mkdir(parents=True)
                (self.old / name).write_text('left')
                result = self.run_script()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual([path.name for path in self.new.iterdir()], [name])

    def test_refuses_a_registration_of_another_account(self):
        self.seed()
        self.assert_refused(self.run_script(account='nobody'))
        self.assertFalse(self.new.exists())

    def test_moves_where_the_account_is_gone(self):
        self.seed()
        self.assert_moved(self.run_script(account='no-such-account'))
        self.assertFalse(self.parent.exists())

    def test_refuses_links_files_and_an_unreadable_unit(self):
        self.seed()
        self.assert_refused(self.run_script(status=1))
        self.new.symlink_to(self.root)
        self.assert_refused(self.run_script())
        self.new.unlink()
        self.new.write_text('')
        self.assert_refused(self.run_script())
        self.new.unlink()
        elsewhere = self.root / 'elsewhere'
        self.old.rename(elsewhere)
        self.old.symlink_to(elsewhere)
        self.assert_refused(self.run_script())

    def test_refuses_another_filesystem(self):
        shared_memory = Path('/dev/shm')
        if not os.access(shared_memory, os.W_OK) or shared_memory.stat().st_dev == self.root.stat().st_dev:
            self.skipTest('needs a second filesystem')
        directory = tempfile.TemporaryDirectory(dir=shared_memory)
        self.addCleanup(directory.cleanup)
        self.seed()
        self.new = Path(directory.name) / 'forgejo-actions-runner'
        self.assert_refused(self.run_script())
        self.new.mkdir()
        self.assert_refused(self.run_script())
        self.assertEqual(list(self.new.iterdir()), [])

    def test_removes_empty_leftovers(self):
        self.old.mkdir(parents=True)
        self.new.mkdir()
        (self.new / '.runner').write_text('registration')
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.parent.exists())

    def test_an_empty_directory_of_another_account_stays(self):
        self.old.mkdir(parents=True)
        for account in ('nobody', 'no-such-account'):
            with self.subTest(account=account):
                result = self.run_script(account=account)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(self.old.is_dir())

    def test_other_files_in_the_old_parent_stay(self):
        self.seed()
        (self.parent / 'data').mkdir()
        result = self.run_script()
        self.assert_moved(result)
        self.assertTrue((self.parent / 'data').is_dir())
        self.assertIn('holds other files', result.stderr)


if __name__ == '__main__':
    unittest.main()
