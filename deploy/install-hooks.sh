#!/bin/bash
# redroid-pve maintenance API 1
# Keep this entry point self-contained for controllers bundling the API 1 runtime.
set -euo pipefail
exec python3 -I - "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" "$@" <<'PY'
import argparse
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile

SOURCE = Path(sys.argv[1])
ROOT = Path('/')
PVE = ROOT / 'etc/pve'
STATE = ROOT / 'var/lib/redroid-pve/install.json'
BINDER = ROOT / 'etc/modules-load.d/redroid-pve.conf'
IDS = [ROOT / 'etc/subuid', ROOT / 'etc/subgid']
VERSION = ROOT / 'usr/local/share/redroid-pve/VERSION'
CONFIG = ROOT / 'usr/local/bin/pve-configure-redroid'


def require(ok, message):
    if not ok:
        raise ValueError(message)


def read_file(path):
    require(path.resolve() == path and not path.is_symlink(), f'Unsafe path: {path}')
    if not path.exists():
        return None
    info = path.stat()
    require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, f'Unsafe file: {path}')
    return dict(data=base64.b64encode(path.read_bytes()).decode(),
                mode=stat.S_IMODE(info.st_mode), uid=info.st_uid, gid=info.st_gid)


def write_file(path, value):
    if value is None:
        path.unlink(missing_ok=True)
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, 'wb') as f:
            f.write(base64.b64decode(value['data'], validate=True))
            f.flush()
            os.fchown(f.fileno(), value['uid'], value['gid'])
            os.fchmod(f.fileno(), value['mode'])
            os.fsync(f.fileno())
        os.replace(tmp, path)
    finally:
        Path(tmp).unlink(missing_ok=True)


def file_value(data, mode):
    return dict(data=base64.b64encode(data).decode(), mode=mode, uid=os.geteuid(), gid=os.getegid())


def storage():
    value = json.loads(subprocess.check_output(
        ['pvesh', 'get', '/storage/local', '--output-format', 'json']))
    path = Path(value['path'])
    require(value['type'] == 'dir' and path.is_absolute() and path.is_dir()
            and path != ROOT and value.get('digest') and value.get('content'),
            'Cannot verify local directory storage')
    require(not value.get('content-dirs'), 'Custom content directories require manual review')
    return value


def set_content(local, content):
    subprocess.run(['pvesh', 'set', '/storage/local', '--digest', local['digest'],
                    '--content', ','.join(sorted(content))], check=True)


def inventory():
    # Read the configuration including snapshot sections. A stopped CT can still
    # depend on both hooks. Do not infer absence from a failing pct command.
    configs = [p for p in (PVE / 'lxc').iterdir() if p.suffix == '.conf']
    blocked = []
    for path in configs:
        text = path.read_text()
        require(text.strip(), f'Cannot verify empty CT config: {path}')
        if any(marker in text for marker in ('redroid-hook.sh', 'redroid-pve-hook.sh',
                                             '# BEGIN redroid-pve runtime', 'androidboot.hardware=redroid')):
            blocked.append(path.stem)
    require(not blocked, 'Still required by CTs (including stopped): ' + ', '.join(sorted(blocked)))
    return configs


def legacy_plan(files, current):
    # v0.0.4 and the pre-1.2.1 FUSE fix differ only in the configurator.
    prior = {'7ece5a74433401e1d0a79c2a8cc501c9edd7975bc4c5f7b805f4994f3164d265',
             '6dbf0d7d5751b12e03e1d5510e1a545cc9044bc62e3c435c002d682284260989'}
    for path, (source, _) in files.items():
        if current[path] is None:
            continue
        data = base64.b64decode(current[path]['data'])
        known = (path == CONFIG and hashlib.sha256(data).hexdigest() in prior
                 or path == VERSION and data.strip() == b'1.2.0')
        require(known or data == (SOURCE / source).read_bytes(),
                f'Unknown legacy file, refusing removal: {path}')
    return {path: None for path in files}


def save_state(state):
    STATE.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    write_file(STATE, file_value(json.dumps(state, sort_keys=True).encode(), 0o600))


def install(files, current, state, local, contents):
    # Read the entire bundle before making any host changes.
    wanted = {p: file_value((SOURCE / name).read_bytes(), mode)
              for p, (name, mode) in files.items()}
    require(all(v['data'] for v in wanted.values()), 'Empty runtime file')
    if state:
        for path, value in current.items():
            require(state['after'][str(path)] == value, f'Changed since installation: {path}')
    original = state or dict(before={str(p): x for p, x in current.items()},
                             storage=local['path'], added='snippets' not in contents)
    added = False
    try:
        subprocess.run(['python3', str(SOURCE / 'pve-configure-redroid.py'),
                        '--prepare-host', '--json'], check=True)
        if 'snippets' not in contents:
            set_content(local, contents | {'snippets'})
            added = True
        for path, value in wanted.items():
            if value != current[path]:
                write_file(path, value)
        version = json.loads(subprocess.check_output([str(CONFIG), '--version']))
        require(version['version'] == VERSION.read_text().strip(), 'Runtime version mismatch')
        print(json.dumps(version))
        original['after'] = {str(p): read_file(p) for p in current}
        save_state(original)
    except BaseException:
        for path, value in current.items():
            if read_file(path) != value:
                write_file(path, value)
        if added:
            latest = storage()
            if latest['path'] == local['path'] and set(latest['content'].split(',')) == contents | {'snippets'}:
                set_content(latest, contents)
        raise
    print('Installed. Baseline:', STATE)


def uninstall(args, files, current, state, local, contents, snippet):
    if not state and not any(current[p] for p in files):
        print('Runtime already absent.')
        return
    cts = inventory()
    require(not local.get('shared'), 'Shared storage: review hook dependencies on all nodes first')
    if state:
        plan = {}
        for path, value in current.items():
            before, after = state['before'][str(path)], state['after'][str(path)]
            if value == before:
                continue  # Already restored, possibly by an interrupted uninstall.
            if path in IDS and (not args.restore_subids or cts):
                print('Keep shared mapping:', path)
                continue
            require(value == after, f'Changed since installation, refusing overwrite: {path}')
            plan[path] = before
    else:
        require(args.legacy, 'No installation backup. Review with --legacy --dry-run first.')
        plan = legacy_plan(files, current)
        print('Legacy installation: preserve Binder, shared mappings and storage settings.')
    purge = False
    if args.purge_storage and state and state['added'] and 'snippets' in contents:
        others = [p for p in snippet.parent.iterdir() if p != snippet] if snippet.parent.exists() else []
        purge = (not others and not state['before'][str(snippet)] and len(contents) > 1
                 and not local.get('shared') and not (PVE / 'corosync.conf').exists()
                 and len(list((PVE / 'nodes').iterdir())) == 1)
        print('Remove snippets content type' if purge else 'Keep snippets: storage shared or in use')
    for path, value in plan.items():
        print('Restore' if value else 'Remove', path)
    if args.dry_run:
        print('Preview only. No changes.')
        return
    if inventory() and any(path in plan for path in IDS):
        raise ValueError('CT inventory changed before mapping restore')
    for path, value in plan.items():
        require(read_file(path) == current[path], f'File changed during uninstall: {path}')
        write_file(path, value)
    if purge:
        require(not snippet.parent.exists() or not any(snippet.parent.iterdir()),
                'Snippets changed, retry without --purge-storage')
        set_content(local, contents - {'snippets'})
    if state:
        STATE.unlink()
    for directory in (VERSION.parent, STATE.parent):
        if directory.is_dir() and not any(directory.iterdir()):
            directory.rmdir()
    print('Runtime uninstall complete.')


def main():
    removing = '--uninstall' in sys.argv[2:]
    parser = argparse.ArgumentParser(allow_abbrev=False, prog='uninstall-hooks.sh' if removing else 'install-hooks.sh')
    parser.add_argument('--uninstall', action='store_true', help=argparse.SUPPRESS)
    parser.add_argument('--dry-run', action='store_true', help='preview uninstall without writing')
    parser.add_argument('--legacy', action='store_true', help='remove matching pre-backup runtime files')
    parser.add_argument('--purge-storage', action='store_true', help='undo eligible snippets change')
    parser.add_argument('--restore-subids', action='store_true', help='restore unchanged mappings if no CT exists')
    args = parser.parse_args(sys.argv[2:])
    require(args.uninstall or not any(vars(args).values()), 'Uninstall options require uninstall-hooks.sh')
    require(os.geteuid() == 0, 'Run as root on the PVE host')
    # Lock an existing directory so even dry-run never creates host files.
    lock = os.open(ROOT / 'var/lib', os.O_RDONLY | os.O_DIRECTORY)
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    local = storage()
    contents = set(local['content'].split(','))
    snippet = Path(local['path']) / 'snippets/redroid-hook.sh'
    files = {snippet: ('redroid-hook.sh', 0o755),
             ROOT / 'usr/share/lxc/hooks/redroid-pve-hook.sh': ('redroid-pve-hook.sh', 0o755),
             ROOT / 'usr/local/bin/pve-create-redroid': ('pve-create-redroid.sh', 0o755),
             CONFIG: ('pve-configure-redroid.py', 0o755),
             VERSION: ('VERSION', 0o644)}
    current = {p: read_file(p) for p in [*files, BINDER, *IDS]}
    saved = read_file(STATE)
    state = None
    if saved is not None:
        require(saved['uid'] == 0 and saved['mode'] == 0o600, 'Unsafe installation backup')
        state = json.loads(base64.b64decode(saved['data']))
        require(state['storage'] == local['path'], 'Storage path changed since install')
        for key in ('before', 'after'):
            require(set(state[key]) == set(map(str, current)), 'Incomplete installation backup')
        for record in state['before'].values():
            if record is not None:
                base64.b64decode(record['data'], validate=True)
                require(all(type(record[k]) is int for k in ('uid', 'gid', 'mode')),
                        'Invalid backup metadata')
    if args.uninstall:
        uninstall(args, files, current, state, local, contents, snippet)
    else:
        install(files, current, state, local, contents)


try:
    main()
except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
    sys.exit(f'Runtime maintenance failed: {error}')
PY
