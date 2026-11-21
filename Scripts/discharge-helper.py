#!/usr/bin/env python3
"""Explicit, optional admin installation. Default/--plan never mutates the system.
No sudoers entries, downloads, shell interpolation, SMC commands or AlDente changes.
Run only after reviewing Documentation/DISCHARGE_HELPER.md.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
HELPER = Path('/Library/PrivilegedHelperTools/com.maccharge.discharge')
STATE = Path('/Library/Application Support/MacCharge/Discharge')
DAEMON = Path('/Library/LaunchDaemons/com.maccharge.discharge.plist')
LABEL = 'com.maccharge.discharge'

class InstallationRefused(RuntimeError):
    pass

def require(condition, message='Unsafe helper installation state'):
    # Checks must remain active under Python's -O mode.
    if not condition:
        raise InstallationRefused(message)

def command(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout

def signed_hash(path, identifier):
    command('/usr/bin/codesign', '--verify', '--strict', str(path))
    output = subprocess.run(['/usr/bin/codesign', '-d', '--verbose=4', str(path)], check=True, capture_output=True, text=True).stderr
    digest = re.search(r'^CDHash=([0-9a-f]{40})$', output, re.M)
    require(re.search('^Identifier=' + re.escape(identifier) + '$', output, re.M), 'Unexpected signing identifier')
    require(digest and re.search('^CodeDirectory .*flags=.*runtime', output, re.M), 'Hardened Runtime signature required')
    return digest.group(1)

def safe_directory(path):
    """Every existing ancestor must be a real root-owned non-writable directory."""
    for candidate in [*reversed(path.parents), path]:
        if not candidate.exists() and not candidate.is_symlink():
            continue
        data = candidate.lstat()
        require(stat.S_ISDIR(data.st_mode) and data.st_uid == 0 and (not data.st_mode & 0o022), f'Unsafe directory: {candidate}')
        # macOS ls displays a '+' mode suffix when an ACL exists. Reject any ACL,
        # including deny-only ACLs, rather than guessing POSIX/ACL effective access.
        listing = command('/bin/ls', '-lde', str(candidate)).splitlines()
        require(len(listing) == 1, f'ACL needs manual review: {candidate}')

def assert_not_running():
    for name in ['MacCharge', 'AlDente', 'battery', 'bclm', 'ampere']:
        result = subprocess.run(['/usr/bin/pgrep', '-x', name], capture_output=True)
        require(result.returncode == 1, f'Close {name} yourself before installing/removing this Helper; this script never quits it')

def root_only():
    require(os.geteuid() == 0, 'Explicit administrator execution required; no changes made')

def write_new(path, data, mode):
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode)
    with os.fdopen(descriptor, 'wb') as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())
    os.chown(path, 0, 0)
    os.chmod(path, mode)

# Fixed names only: transaction JSON never supplies filesystem paths or commands.
PAYLOADS = {
    'helper': ('com.maccharge.discharge', 0o755, 32 * 1024 * 1024),
    'configuration': ('configuration.json', 0o600, 4096),
    'daemon': ('com.maccharge.discharge.plist', 0o644, 65536),
}

def fixed_paths():
    return {'helper': HELPER, 'configuration': STATE / 'configuration.json', 'daemon': DAEMON}

def transaction_path():
    return STATE / 'installation'

def installation_transaction_status():
    try:
        transaction_path().lstat()
        return True
    except FileNotFoundError:
        return False
    except PermissionError:
        return None  # Unprivileged plan cannot inspect a root-only directory.

def require_no_transaction():
    require(not os.path.lexists(transaction_path()), 'Installation transaction remains. Run repair before install, update or removal')

def fsync_directory(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)

def read_secure(path, maximum=32 * 1024 * 1024):
    safe_directory(path.parent)
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, 'rb') as stream:
        data = os.fstat(stream.fileno())
        require(stat.S_ISREG(data.st_mode) and data.st_uid == 0 and data.st_nlink == 1
                and not data.st_mode & 0o022 and 0 < data.st_size <= maximum, f'Unsafe file: {path}')
        require(len(command('/bin/ls', '-le', str(path)).splitlines()) == 1, f'File ACL requires review: {path}')
        content = stream.read(maximum + 1)
        require(len(content) == data.st_size, f'File changed during read: {path}')
        return content

def digest(data):
    return hashlib.sha256(data).hexdigest()

def validate_configuration(data, expected_uid=None):
    value = json.loads(data)
    require(type(value) is dict and set(value) == {'clientUID', 'clientCDHash'}, 'Invalid authorization record')
    require(type(value['clientUID']) is int and 501 <= value['clientUID'] <= 4294967295, 'Invalid authorized UID')
    require(type(value['clientCDHash']) is str and re.fullmatch('[0-9a-f]{40}', value['clientCDHash']), 'Invalid app identity')
    require(expected_uid is None or value['clientUID'] == expected_uid, 'Only the previously authorized account may update this installation')
    return value

def daemon_payload():
    return plistlib.dumps({'Label': LABEL, 'ProgramArguments': [str(HELPER), '--serve'],
        'MachServices': {LABEL: True}, 'RunAtLoad': True,
        'KeepAlive': {'SuccessfulExit': False}, 'ThrottleInterval': 10,
        'ProcessType': 'Background', 'UserName': 'root'})

def validate_daemon(data):
    require(plistlib.loads(data) == plistlib.loads(daemon_payload()), 'Daemon configuration differs from the fixed MacCharge service')

def service_loaded():
    result = subprocess.run(['/bin/launchctl', 'print', 'system/' + LABEL], capture_output=True, text=True,
                            env={**os.environ, 'LANG': 'C', 'LC_ALL': 'C'})
    if result.returncode == 0:
        return True
    require('Could not find service' in result.stderr or 'Could not find specified service' in result.stderr,
            'Unable to establish whether the Helper is loaded; no files changed')
    return False

def stop_registered_service():
    if service_loaded():
        command('/bin/launchctl', 'bootout', 'system/' + LABEL)
    if os.path.lexists(STATE / 'session.json'):
        # Recovery code is never removed while a discharge journal survives.
        # Start the current fixed daemon if possible, leaving transaction intact.
        if DAEMON.exists() and not service_loaded():
            command('/bin/launchctl', 'bootstrap', 'system', str(DAEMON))
        raise InstallationRefused('Discharge recovery record remains. Helper files and installation backup were preserved; confirm power restoration before repair')

def atomic_replace(path, data, mode):
    safe_directory(path.parent)
    descriptor, temporary = tempfile.mkstemp(prefix='.maccharge-install-', dir=path.parent)
    try:
        with os.fdopen(descriptor, 'wb') as stream:
            os.fchmod(stream.fileno(), mode)
            stream.write(data); stream.flush(); os.fsync(stream.fileno())
        command('/bin/chmod', '-N', temporary)
        os.replace(temporary, path)
        fsync_directory(path.parent)
    finally:
        if os.path.lexists(temporary):
            os.unlink(temporary)

def load_transaction():
    directory = transaction_path()
    safe_directory(directory)
    manifest = directory / 'transaction.json'
    if not os.path.lexists(manifest):
        require(not list(directory.iterdir()), 'Incomplete transaction metadata. Files preserved for administrator inspection')
        return None  # Crash after manifest-last cleanup; no activation to undo.
    value = json.loads(read_secure(manifest, 16384))
    require(type(value) is dict and set(value) == {'version', 'state', 'hadPrevious', 'oldLoaded', 'clientUID', 'hashes'}, 'Invalid installation transaction')
    require(type(value['version']) is int and value['version'] == 1 and value['state'] in ['prepared', 'committed', 'rolledBack'], 'Unknown transaction version or state')
    require(type(value['hadPrevious']) is bool and type(value['oldLoaded']) is bool, 'Invalid transaction flags')
    require(type(value['clientUID']) is int and 501 <= value['clientUID'] <= 4294967295, 'Invalid transaction account')
    require(type(value['hashes']) is dict, 'Invalid transaction hashes')
    expected = {'next-' + key for key in PAYLOADS}
    if value['hadPrevious']:
        expected |= {'previous-' + key for key in PAYLOADS}
    require(set(value['hashes']) == expected, 'Unexpected transaction payload names')
    for hash_value in value['hashes'].values():
        require(type(hash_value) is str and re.fullmatch('[0-9a-f]{64}', hash_value), 'Invalid payload checksum')
    require({path.name for path in directory.iterdir()} <= expected | {'transaction.json'}, 'Unknown files in transaction; nothing deleted')
    if value['state'] == 'prepared':
        for name in expected:
            key = name.split('-', 1)[1]
            require(digest(read_secure(directory / name, PAYLOADS[key][2])) == value['hashes'][name], 'Incomplete or changed installation backup; nothing replaced')
        for prefix in ['next'] + (['previous'] if value['hadPrevious'] else []):
            validate_configuration(read_secure(directory / (prefix + '-configuration'), 4096), value['clientUID'])
            validate_daemon(read_secure(directory / (prefix + '-daemon'), 65536))
            signed_hash(directory / (prefix + '-helper'), LABEL)
    return value

def check_current_files(value, final=None):
    for key, path in fixed_paths().items():
        if not os.path.lexists(path):
            require(final is None or final == 'absent', f'Expected installed file is missing: {path}')
            continue
        require(final != 'absent', 'Unexpected installed file after rollback')
        checksum = digest(read_secure(path, PAYLOADS[key][2]))
        names = [final + '-' + key] if final else [prefix + '-' + key for prefix in ['next', 'previous']]
        require(checksum in [value['hashes'][name] for name in names if name in value['hashes']],
                f'Installed file changed outside this transaction: {path}; nothing overwritten')

def save_transaction(value):
    atomic_replace(transaction_path() / 'transaction.json', json.dumps(value).encode(), 0o600)

def clear_transaction(value):
    directory = transaction_path()
    expected = set(value['hashes']) | {'transaction.json'}
    require({path.name for path in directory.iterdir()} <= expected, 'Unknown backup files; transaction preserved')
    for name in value['hashes']:
        path = directory / name
        if os.path.lexists(path):
            read_secure(path, PAYLOADS[name.split('-', 1)[1]][2])
            path.unlink()
    fsync_directory(directory)
    (directory / 'transaction.json').unlink()  # Always remove the manifest last.
    fsync_directory(directory)
    directory.rmdir(); fsync_directory(STATE)

def rollback_transaction(value):
    require(value['state'] == 'prepared', 'Only a pending transaction may roll back')
    stop_registered_service()
    check_current_files(value)
    if value['hadPrevious']:
        for key, path in fixed_paths().items():
            atomic_replace(path, read_secure(transaction_path() / ('previous-' + key), PAYLOADS[key][2]), PAYLOADS[key][1])
        if value['oldLoaded']:
            command('/bin/launchctl', 'bootstrap', 'system', str(DAEMON))
    else:
        for path in fixed_paths().values():
            if os.path.lexists(path):
                path.unlink(); fsync_directory(path.parent)
    value['state'] = 'rolledBack'; save_transaction(value)
    clear_transaction(value)
    if not value['hadPrevious'] and not list(STATE.iterdir()):
        STATE.rmdir(); fsync_directory(STATE.parent)

def repair_installation():
    root_only(); assert_not_running()
    safe_directory(STATE)
    require(os.path.lexists(transaction_path()), 'No installation transaction to repair')
    value = load_transaction()
    if value is None:
        transaction_path().rmdir(); fsync_directory(STATE)
        print('Completed interrupted transaction cleanup. Installed files were not changed.')
        return
    require(int(os.environ.get('SUDO_UID', '-1')) == value['clientUID'], 'Repair must be authorized by the installation account')
    if value['state'] == 'prepared':
        rollback_transaction(value)
        print('Interrupted installation rolled back. No discharge requested.')
    else:
        final = 'next' if value['state'] == 'committed' else ('previous' if value['hadPrevious'] else 'absent')
        check_current_files(value, final=final)
        clear_transaction(value)
        print('Completed interrupted installation cleanup. No discharge requested.')

def transactional_install(app, updating=False):
    root_only(); assert_not_running()
    uid = int(os.environ.get('SUDO_UID', '-1'))
    require(501 <= uid <= 4294967295, 'Run via sudo from the account authorizing MacCharge')
    for parent in [HELPER.parent, DAEMON.parent, STATE]:
        safe_directory(parent)
    require_no_transaction()
    require(not os.path.lexists(STATE / 'session.json'), 'Power restoration must finish before installation or update')
    paths = fixed_paths()
    had_previous = all(os.path.lexists(path) for path in paths.values())
    require(updating == had_previous, 'Use update for a complete existing installation; use repair for an interrupted transaction')
    if not updating:
        require(not any(os.path.lexists(path) for path in paths.values()), 'Unrecognized partial installation; files preserved for administrator inspection')
        require(not STATE.exists() or not list(STATE.iterdir()), 'Existing state is not empty; installation refused')
    require(app.is_dir() and not app.is_symlink() and app.suffix == '.app', 'Expected an actual .app directory')
    client_hash = signed_hash(app, 'com.maccharge.MacCharge')
    source = app / 'Contents/Helpers/MacChargeDischargeHelper'
    helper_hash = signed_hash(source, LABEL)
    old_loaded = service_loaded()
    require(had_previous or not old_loaded, 'Unknown loaded Helper; no files changed')
    previous = {}
    if updating:
        previous = {key: read_secure(path, PAYLOADS[key][2]) for key, path in paths.items()}
        validate_configuration(previous['configuration'], uid)
        validate_daemon(previous['daemon'])
        signed_hash(HELPER, LABEL)
    for directory in [HELPER.parent, DAEMON.parent, STATE.parent]:
        os.makedirs(directory, mode=0o755, exist_ok=True)
        safe_directory(directory)
    if not STATE.exists():
        os.mkdir(STATE, 0o700); command('/bin/chmod', '-N', str(STATE)); fsync_directory(STATE.parent)
    # Publish a complete durable backup before changing any installed file.
    # Staging directories interrupted before publication never authorize changes.
    with tempfile.TemporaryDirectory(prefix='.MacCharge-install-stage-', dir=STATE.parent) as staging:
        stage = Path(staging)
        shutil.copyfile(source, stage / 'next-helper'); os.chmod(stage / 'next-helper', 0o755)
        require(signed_hash(stage / 'next-helper', LABEL) == helper_hash, 'Staged Helper signature changed')
        require(signed_hash(app, 'com.maccharge.MacCharge') == client_hash, 'App changed during staging')
        next_values = {'helper': read_secure(stage / 'next-helper'),
                       'configuration': json.dumps({'clientUID': uid, 'clientCDHash': client_hash}).encode(),
                       'daemon': daemon_payload()}
        for key, data in next_values.items():
            if key == 'helper':
                with open(stage / 'next-helper', 'rb+') as stream:
                    os.fsync(stream.fileno())
            else:
                write_new(stage / ('next-' + key), data, 0o600)
        for key, data in previous.items():
            write_new(stage / ('previous-' + key), data, 0o700 if key == 'helper' else 0o600)
        hashes = {'next-' + key: digest(data) for key, data in next_values.items()}
        hashes.update({'previous-' + key: digest(data) for key, data in previous.items()})
        value = {'version': 1, 'state': 'prepared', 'hadPrevious': updating,
                 'oldLoaded': old_loaded, 'clientUID': uid, 'hashes': hashes}
        write_new(stage / 'transaction.json', json.dumps(value).encode(), 0o600)
        fsync_directory(stage)
        os.rename(stage, transaction_path()); fsync_directory(STATE); fsync_directory(STATE.parent)
    try:
        value = load_transaction()
        require(value is not None, 'Installation transaction disappeared before activation')
        stop_registered_service()
        check_current_files(value)
        for key, path in paths.items():
            atomic_replace(path, next_values[key], PAYLOADS[key][1])
        command('/bin/launchctl', 'bootstrap', 'system', str(DAEMON))
    except (InstallationRefused, OSError, subprocess.SubprocessError, ValueError) as original:
        try:
            verified = load_transaction()
            if verified is not None:
                rollback_transaction(verified)
        except (InstallationRefused, OSError, subprocess.SubprocessError, ValueError) as rollback:
            raise InstallationRefused(f'Installation failed: {original}. Rollback pending: {rollback}. Files and backup preserved; run repair after confirming power restoration') from original
        raise InstallationRefused(f'Installation failed and previous state was restored: {original}') from original
    # A committed manifest makes cleanup restartable even after backup deletion.
    value['state'] = 'committed'; save_transaction(value)
    clear_transaction(value)
    print('Helper files installed and launchd registration accepted. Verify Helper status in MacCharge. No trial or discharge requested.')


def install(app):
    transactional_install(app, updating=False)


def remove():
    root_only()
    assert_not_running()
    for parent in [STATE, HELPER.parent, DAEMON.parent]:
        safe_directory(parent)
    require_no_transaction()
    # After MacCharge exits, the root invalidation handler restores and clears
    # its journal. Never delete a journal or remove recovery code on failure.
    require(not os.path.lexists(STATE / 'session.json'), 'Recovery record remains. Removal refused; use MacCharge recovery first')
    for path in [HELPER, DAEMON, STATE / 'configuration.json']:
        data = path.lstat()
        require(stat.S_ISREG(data.st_mode) and data.st_uid == 0 and (not data.st_mode & 0o022) and (data.st_nlink == 1), 'Unsafe helper installation state')
    command('/bin/launchctl', 'bootout', 'system', str(DAEMON))
    # Recheck after bootout: a signed client could have started a session between
    # the first check and daemon termination. Preserve all recovery code if so.
    if os.path.lexists(STATE / 'session.json'):
        try:
            command('/bin/launchctl', 'bootstrap', 'system', str(DAEMON))
        except (OSError, subprocess.SubprocessError) as error:
            raise InstallationRefused(
                'A recovery record appeared during removal. Helper files were preserved, '
                'but restarting recovery failed. Do not delete the record or Helper; '
                'administrator recovery is required.'
            ) from error
        raise InstallationRefused(
            'A recovery record appeared during removal. Helper restarted for recovery; '
            'nothing was deleted. Confirm restoration in MacCharge before retrying.'
        )
    # The daemon is stopped; no new journal can be created. Only exact known files.
    for path in [HELPER, DAEMON, STATE / 'configuration.json']:
        path.unlink()
    STATE.rmdir()
    print('Helper removed. Native charge-limit restoration is separately available in MacCharge before removal.')

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['plan', 'install', 'update', 'repair', 'remove'], nargs='?', default='plan')
    parser.add_argument('--app', type=Path, default=ROOT / 'dist/MacCharge.app')
    args = parser.parse_args()
    if args.action == 'plan':
        print(json.dumps({'installed': HELPER.exists(), 'helper': str(HELPER), 'daemon': str(DAEMON),
            'state': str(STATE), 'installationRecoveryRequired': installation_transaction_status(), 'SMC': 'CHIE only: 00/08, hex_, one byte',
            'authorization': 'explicit root install; one user UID + exact app CDHash',
            'writesRequested': False, 'sudoersChanges': False}, indent=2))
    elif args.action == 'install':
        install(args.app.absolute())
    elif args.action == 'update':
        transactional_install(args.app.absolute(), updating=True)
    elif args.action == 'repair':
        repair_installation()
    else:
        remove()

if __name__ == '__main__':
    try:
        main()
    except (InstallationRefused, OSError, subprocess.SubprocessError, ValueError) as error:
        sys.exit(f'Refused: {error}')
    except KeyboardInterrupt:
        sys.exit('Interrupted. Any published installation transaction was preserved. Use repair before retrying if a transaction remains.')
