"""Mock-only installer regression tests. Never invokes a system command or sudo."""
import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest.mock import Mock, patch

SCRIPT = Path(__file__).resolve().parents[2] / 'Scripts/discharge-helper.py'
spec = importlib.util.spec_from_file_location('discharge_installer', SCRIPT)
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class RemovalTests(unittest.TestCase):
    def setUp(self):
        self.command = Mock(return_value='')
        self.metadata = Mock(st_mode=0o100600, st_uid=0, st_nlink=1)
        self.patches = [patch.object(installer, 'root_only'),
                        patch.object(installer, 'assert_not_running'),
                        patch.object(installer, 'safe_directory'),
                        patch.object(installer, 'require_no_transaction'),
                        patch.object(installer, 'command', self.command),
                        patch.object(Path, 'lstat', return_value=self.metadata)]
        for item in self.patches:
            item.start()
            self.addCleanup(item.stop)

    def test_existing_recovery_record_prevents_bootout(self):
        with patch.object(installer.os.path, 'lexists', return_value=True), \
                patch.object(Path, 'unlink') as unlink:
            with self.assertRaises(installer.InstallationRefused):
                installer.remove()
            self.command.assert_not_called()
            unlink.assert_not_called()

    def test_record_appearing_during_bootout_restarts_helper_without_deletion(self):
        with patch.object(installer.os.path, 'lexists', side_effect=[False, True]), \
                patch.object(Path, 'unlink') as unlink, patch.object(Path, 'rmdir') as rmdir:
            with self.assertRaisesRegex(installer.InstallationRefused, 'restarted for recovery'):
                installer.remove()
            self.assertEqual([call.args[1] for call in self.command.call_args_list], ['bootout', 'bootstrap'])
            unlink.assert_not_called()
            rmdir.assert_not_called()

    def test_failed_recovery_restart_preserves_all_files(self):
        self.command.side_effect = ['', subprocess.CalledProcessError(1, 'launchctl')]
        with patch.object(installer.os.path, 'lexists', side_effect=[False, True]), \
                patch.object(Path, 'unlink') as unlink:
            with self.assertRaisesRegex(installer.InstallationRefused, 'restarting recovery failed'):
                installer.remove()
            unlink.assert_not_called()

    def test_clean_removal_deletes_only_known_files_after_bootout(self):
        with patch.object(installer.os.path, 'lexists', return_value=False), \
                patch.object(Path, 'unlink', autospec=True) as unlink, \
                patch.object(Path, 'rmdir', autospec=True) as rmdir:
            installer.remove()
            self.command.assert_called_once_with('/bin/launchctl', 'bootout', 'system', str(installer.DAEMON))
            self.assertEqual([call.args[0] for call in unlink.call_args_list],
                             [installer.HELPER, installer.DAEMON, installer.STATE / 'configuration.json'])
            rmdir.assert_called_once_with(installer.STATE)

    def test_explicit_guard_rejects_invalid_state(self):
        with self.assertRaises(installer.InstallationRefused):
            installer.require(False, 'refused')


if __name__ == '__main__':
    unittest.main()
