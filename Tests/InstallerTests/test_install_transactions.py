"""Transaction integration fixtures use only a temporary tree, with all OS tools,
root authorization, signatures, ownership and process checks replaced by fakes.
No test can target /Library, launchctl, SMC or another application.
"""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[2] / 'Scripts/discharge-helper.py'
spec = importlib.util.spec_from_file_location('installer_transaction_tests', SCRIPT)
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class InstallationTransactionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='MacCharge-installer-test-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.app = self.root / 'MacCharge.app'
        source = self.app / 'Contents/Helpers/MacChargeDischargeHelper'
        source.parent.mkdir(parents=True)
        source.write_bytes(b'new signed helper fixture')
        self.loaded = False
        self.fail_bootstrap = False
        self.crash_bootstrap = False
        self.calls = []
        self.patches = [
            patch.object(installer, 'HELPER', self.root / 'PrivilegedHelperTools/helper'),
            patch.object(installer, 'DAEMON', self.root / 'LaunchDaemons/service.plist'),
            patch.object(installer, 'STATE', self.root / 'Support/Discharge'),
            patch.object(installer, 'root_only'), patch.object(installer, 'assert_not_running'),
            patch.object(installer, 'safe_directory'),
            patch.object(installer, 'signed_hash', return_value='a' * 40),
            patch.object(installer, 'service_loaded', side_effect=lambda: self.loaded),
            patch.object(installer, 'command', side_effect=self.command),
            patch.object(installer, 'read_secure', side_effect=lambda path, maximum=0: Path(path).read_bytes()),
            patch.object(installer, 'write_new', side_effect=self.write_new),
            patch.dict(os.environ, {'SUDO_UID': '501'}),
        ]
        for item in self.patches:
            item.start(); self.addCleanup(item.stop)

    def write_new(self, path, data, mode):
        with open(path, 'xb') as stream:
            stream.write(data)
        os.chmod(path, mode)

    def command(self, *args):
        self.calls.append(args)
        if args[0] == '/bin/launchctl':
            if args[1] == 'bootout':
                self.loaded = False
            elif args[1] == 'bootstrap':
                if self.crash_bootstrap:
                    self.crash_bootstrap = False
                    raise SystemExit('simulated installer termination')
                if self.fail_bootstrap:
                    self.fail_bootstrap = False
                    raise subprocess.CalledProcessError(1, args)
                self.loaded = True
        return ''

    def old_installation(self):
        paths = installer.fixed_paths()
        for path in paths.values():
            path.parent.mkdir(parents=True, exist_ok=True)
        old = {'helper': b'old signed helper fixture',
               'configuration': json.dumps({'clientUID': 501, 'clientCDHash': 'b' * 40}).encode(),
               'daemon': installer.daemon_payload()}
        for key, path in paths.items():
            path.write_bytes(old[key])
        self.loaded = True
        return old

    def test_fresh_install_failure_rolls_back_all_fixed_files_and_allows_retry(self):
        self.fail_bootstrap = True
        with self.assertRaisesRegex(installer.InstallationRefused, 'previous state was restored'):
            installer.transactional_install(self.app)
        self.assertTrue(all(not path.exists() for path in installer.fixed_paths().values()))
        self.assertFalse(installer.transaction_path().exists())
        installer.transactional_install(self.app)
        self.assertTrue(self.loaded)
        self.assertFalse(installer.transaction_path().exists())
        self.assertEqual(installer.HELPER.read_bytes(), b'new signed helper fixture')

    def test_update_failure_restores_original_helper_authorization_and_registration(self):
        old = self.old_installation()
        self.fail_bootstrap = True
        with self.assertRaisesRegex(installer.InstallationRefused, 'previous state was restored'):
            installer.transactional_install(self.app, updating=True)
        for key, path in installer.fixed_paths().items():
            self.assertEqual(path.read_bytes(), old[key])
        self.assertTrue(self.loaded)
        self.assertFalse(installer.transaction_path().exists())

    def test_process_termination_leaves_backup_for_explicit_repair(self):
        old = self.old_installation()
        self.crash_bootstrap = True
        with self.assertRaises(SystemExit):
            installer.transactional_install(self.app, updating=True)
        self.assertTrue(installer.transaction_path().exists())
        installer.repair_installation()
        for key, path in installer.fixed_paths().items():
            self.assertEqual(path.read_bytes(), old[key])
        self.assertFalse(installer.transaction_path().exists())

    def test_committed_cleanup_failure_preserves_new_install_on_repair(self):
        self.old_installation()
        with patch.object(installer, 'clear_transaction', side_effect=OSError('cleanup interrupted')):
            with self.assertRaises(OSError):
                installer.transactional_install(self.app, updating=True)
        self.assertEqual(installer.load_transaction()['state'], 'committed')
        installer.repair_installation()
        self.assertEqual(installer.HELPER.read_bytes(), b'new signed helper fixture')
        self.assertFalse(installer.transaction_path().exists())

    def test_corrupt_backup_prevents_repair_without_overwriting_installed_files(self):
        self.old_installation(); self.crash_bootstrap = True
        with self.assertRaises(SystemExit):
            installer.transactional_install(self.app, updating=True)
        before = {key: path.read_bytes() for key, path in installer.fixed_paths().items()}
        (installer.transaction_path() / 'previous-helper').write_bytes(b'corrupt backup')
        with self.assertRaisesRegex(installer.InstallationRefused, 'Incomplete or changed'):
            installer.repair_installation()
        self.assertEqual(before, {key: path.read_bytes() for key, path in installer.fixed_paths().items()})
        self.assertTrue(installer.transaction_path().exists())

    def test_discharge_journal_prevents_rollback_and_is_never_deleted(self):
        self.old_installation(); self.crash_bootstrap = True
        with self.assertRaises(SystemExit):
            installer.transactional_install(self.app, updating=True)
        journal = installer.STATE / 'session.json'
        journal.write_bytes(b'durable discharge recovery fixture')
        with self.assertRaisesRegex(installer.InstallationRefused, 'Discharge recovery record remains'):
            installer.repair_installation()
        self.assertEqual(journal.read_bytes(), b'durable discharge recovery fixture')
        self.assertTrue(installer.transaction_path().exists())

    def test_unknown_external_file_change_is_not_overwritten_by_repair(self):
        self.old_installation(); self.crash_bootstrap = True
        with self.assertRaises(SystemExit):
            installer.transactional_install(self.app, updating=True)
        installer.HELPER.write_bytes(b'unrecognized external replacement')
        with self.assertRaisesRegex(installer.InstallationRefused, 'changed outside this transaction'):
            installer.repair_installation()
        self.assertEqual(installer.HELPER.read_bytes(), b'unrecognized external replacement')
        self.assertTrue(installer.transaction_path().exists())


    def test_failure_at_each_fixed_file_replacement_restores_previous_installation(self):
        original_replace = installer.atomic_replace
        for failing_key in ['helper', 'configuration', 'daemon']:
            with self.subTest(failing_key=failing_key):
                old = self.old_installation()
                failed = False
                def replace(path, data, mode):
                    nonlocal failed
                    if path == installer.fixed_paths()[failing_key] and not failed:
                        failed = True
                        raise OSError('injected atomic replacement failure')
                    return original_replace(path, data, mode)
                with patch.object(installer, 'atomic_replace', side_effect=replace):
                    with self.assertRaisesRegex(installer.InstallationRefused, 'previous state was restored'):
                        installer.transactional_install(self.app, updating=True)
                self.assertTrue(failed and self.loaded)
                self.assertEqual(old, {key: path.read_bytes() for key, path in installer.fixed_paths().items()})
                self.assertFalse(installer.transaction_path().exists())

    def test_repair_after_partial_committed_backup_deletion_keeps_new_installation(self):
        self.old_installation()
        original_unlink = Path.unlink
        deleted = 0
        def unlink(path, *args, **kwargs):
            nonlocal deleted
            if path.parent == installer.transaction_path() and path.name.startswith(('next-', 'previous-')):
                deleted += 1
                if deleted == 2:
                    raise SystemExit('simulated termination during committed cleanup')
            return original_unlink(path, *args, **kwargs)
        with patch.object(Path, 'unlink', new=unlink):
            with self.assertRaises(SystemExit):
                installer.transactional_install(self.app, updating=True)
        self.assertEqual(installer.load_transaction()['state'], 'committed')
        installer.repair_installation()
        self.assertEqual(installer.HELPER.read_bytes(), b'new signed helper fixture')
        self.assertFalse(installer.transaction_path().exists())

    def test_rollback_preserves_previously_unloaded_registration_state(self):
        self.old_installation(); self.loaded = False; self.crash_bootstrap = True
        with self.assertRaises(SystemExit):
            installer.transactional_install(self.app, updating=True)
        installer.repair_installation()
        self.assertFalse(self.loaded)
        self.assertFalse(installer.transaction_path().exists())


    def test_repair_interrupted_during_rollback_can_be_retried(self):
        old = self.old_installation(); self.crash_bootstrap = True
        with self.assertRaises(SystemExit):
            installer.transactional_install(self.app, updating=True)
        original_replace = installer.atomic_replace
        def replace(path, data, mode):
            if path == installer.fixed_paths()['configuration']:
                raise OSError('rollback interrupted at configuration')
            return original_replace(path, data, mode)
        with patch.object(installer, 'atomic_replace', side_effect=replace):
            with self.assertRaises(OSError):
                installer.repair_installation()
        self.assertEqual(installer.load_transaction()['state'], 'prepared')
        installer.repair_installation()
        self.assertEqual(old, {key: path.read_bytes() for key, path in installer.fixed_paths().items()})
        self.assertTrue(self.loaded)
        self.assertFalse(installer.transaction_path().exists())

    def test_failed_previous_registration_keeps_backup_for_repair_retry(self):
        old = self.old_installation(); self.crash_bootstrap = True
        with self.assertRaises(SystemExit):
            installer.transactional_install(self.app, updating=True)
        self.fail_bootstrap = True
        with self.assertRaises(subprocess.CalledProcessError):
            installer.repair_installation()
        self.assertEqual(installer.load_transaction()['state'], 'prepared')
        installer.repair_installation()
        self.assertEqual(old, {key: path.read_bytes() for key, path in installer.fixed_paths().items()})
        self.assertTrue(self.loaded)
        self.assertFalse(installer.transaction_path().exists())

    def test_partial_rollback_cleanup_does_not_reactivate_the_new_helper(self):
        old = self.old_installation(); self.crash_bootstrap = True
        with self.assertRaises(SystemExit):
            installer.transactional_install(self.app, updating=True)
        original_unlink = Path.unlink
        deleted = 0
        def unlink(path, *args, **kwargs):
            nonlocal deleted
            if path.parent == installer.transaction_path() and path.name.startswith(('next-', 'previous-')):
                deleted += 1
                if deleted == 2:
                    raise SystemExit('interrupted after rollback committed')
            return original_unlink(path, *args, **kwargs)
        with patch.object(Path, 'unlink', new=unlink):
            with self.assertRaises(SystemExit):
                installer.repair_installation()
        self.assertEqual(installer.load_transaction()['state'], 'rolledBack')
        bootstrap_count = sum(args[0:2] == ('/bin/launchctl', 'bootstrap') for args in self.calls)
        installer.repair_installation()
        self.assertEqual(bootstrap_count, sum(args[0:2] == ('/bin/launchctl', 'bootstrap') for args in self.calls))
        self.assertEqual(old, {key: path.read_bytes() for key, path in installer.fixed_paths().items()})
        self.assertTrue(self.loaded)


if __name__ == '__main__':
    unittest.main()
