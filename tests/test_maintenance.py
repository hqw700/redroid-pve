"""Exercise both shell entry points against an isolated filesystem and fake PVE API."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class MaintenanceTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = root = Path(tmp.name).resolve()
        self.deploy = root / 'deploy'
        shutil.copytree(Path(__file__).resolve().parents[1] / 'deploy', self.deploy)
        for path in ('var/lib/vz', 'etc/pve/lxc', 'etc/pve/nodes/pve', 'proc', 'bin'):
            (root / path).mkdir(parents=True)
        self.storage = root / 'storage.json'
        self.local = dict(type='dir', path=str(root / 'var/lib/vz'),
                          content='images,rootdir,iso,vztmpl,backup', digest='fixture')
        self.storage.write_text(json.dumps(self.local))
        self.snippet = root / 'var/lib/vz/snippets/redroid-hook.sh'
        self.hook = root / 'usr/share/lxc/hooks/redroid-pve-hook.sh'
        self.config = root / 'usr/local/bin/pve-configure-redroid'
        self.state = root / 'var/lib/redroid-pve/install.json'
        self.binder = root / 'etc/modules-load.d/redroid-pve.conf'
        self.uid = root / 'etc/subuid'
        (root / 'proc/filesystems').write_text('nodev\tbinder\n')
        # Test-only rewriting: the production installer has no alternate-root option.
        path = self.deploy / 'install-hooks.sh'
        text = path.read_text()
        self.assertIn("ROOT = Path('/')", text)
        text = text.replace("ROOT = Path('/')", f"ROOT = Path({str(root)!r})")
        text = text.replace("os.geteuid() == 0", "True").replace("saved['uid'] == 0", "saved['uid'] == os.geteuid()")
        path.write_text(text)
        path = self.deploy / 'pve-configure-redroid.py'
        text = path.read_text().replace('os.geteuid()', '0')
        for name in ('proc/filesystems', 'etc/modules-load.d/redroid-pve.conf', 'etc/subuid', 'etc/subgid'):
            self.assertIn(f'Path("/{name}")', text)
            text = text.replace(f'Path("/{name}")', f'Path({str(root / name)!r})')
        path.write_text(text)
        fake = root / 'bin/pvesh'
        fake.write_text("""#!/usr/bin/env python3
import sys, json
from pathlib import Path
p = Path(__file__).resolve().parents[1] / 'storage.json'
s = json.loads(p.read_text())
if sys.argv[1] == 'get':
    assert sys.argv[2:] == ['/storage/local', '--output-format', 'json']
    print(json.dumps(s))
else:
    assert sys.argv[1:5] == ['set', '/storage/local', '--digest', s['digest']]
    if p.with_suffix('.fail').exists():
        sys.exit(1)
    assert sys.argv[5] == '--content'
    s.update(content=sys.argv[6], digest=s['digest']+'x')
    p.write_text(json.dumps(s))
""")
        fake.chmod(0o755)
        self.env = dict(os.environ, PATH=str(root / 'bin') + ':' + os.environ['PATH'])

    def invoke(self, *args, install=False, fail=False):
        script = 'install-hooks.sh' if install else 'uninstall-hooks.sh'
        result = subprocess.run(['bash', str(self.deploy / script), *args], env=self.env,
                                capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode != 0, fail, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def content(self):
        return set(json.loads(self.storage.read_text())['content'].split(','))

    def test_clean_roundtrip_and_noop(self):
        self.invoke(install=True)
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o600)
        original = set(self.local['content'].split(','))
        self.assertEqual(self.content(), original | {'snippets'})
        self.assertTrue(self.snippet.exists() and self.config.exists())
        before = self.state.read_bytes()
        self.invoke('--dry-run', '--purge-storage')
        self.assertEqual(self.state.read_bytes(), before)
        self.assertIn('snippets', self.content())
        self.invoke('--purge-storage', '--restore-subids')
        for p in (self.hook, self.snippet, self.config, self.binder, self.uid, self.state):
            self.assertFalse(p.exists(), p)
        self.assertEqual(self.content(), original)
        self.assertIn('already absent', self.invoke())

    def test_reinstall_keeps_first_backup_and_permissions(self):
        self.hook.parent.mkdir(parents=True)
        self.hook.write_text('previous hook')
        self.hook.chmod(0o640)
        self.binder.parent.mkdir()
        self.binder.write_text('uinput\n')
        self.uid.write_text('user:123:456\nroot:100000:65536\n')
        self.invoke(install=True)
        self.invoke(install=True)
        self.invoke('--restore-subids')
        self.assertEqual(self.uid.read_text(), 'user:123:456\nroot:100000:65536\n')
        self.assertEqual(self.binder.read_text(), 'uinput\n')
        self.assertEqual(self.hook.read_text(), 'previous hook')
        self.assertEqual(self.hook.stat().st_mode & 0o777, 0o640)

    def test_dependency_blocks_even_snapshot_or_stopped(self):
        self.invoke(install=True)
        ct = self.root / 'etc/pve/lxc/210.conf'
        for entry in ('hookscript: local:snippets/redroid-hook.sh',
                      '[old]\nlxc.hook.mount: /usr/share/lxc/hooks/redroid-pve-hook.sh'):
            ct.write_text(entry)
            self.assertIn('210', self.invoke(fail=True))
            self.assertTrue(self.hook.exists() and self.snippet.exists())
        ct.write_text('hostname: unrelated')
        self.invoke('--restore-subids')
        self.assertTrue(self.uid.exists())
        self.assertEqual(ct.read_text(), 'hostname: unrelated')

    def test_changed_file_and_unsafe_path_block_before_removal(self):
        self.invoke(install=True)
        self.config.write_text('custom')
        self.invoke(fail=True)
        self.invoke(install=True, fail=True)
        self.assertTrue(self.snippet.exists())
        self.config.unlink()
        self.config.symlink_to(self.binder)
        self.invoke(fail=True)
        self.assertTrue(self.hook.exists())

    def test_failed_storage_update_rolls_back_preparation(self):
        self.storage.with_suffix('.fail').touch()
        self.invoke(install=True, fail=True)
        for p in (self.state, self.hook, self.binder, self.uid):
            self.assertFalse(p.exists(), p)

    def test_failed_uninstall_can_be_retried(self):
        self.invoke(install=True)
        self.storage.with_suffix('.fail').touch()
        self.invoke('--purge-storage', fail=True)
        self.assertTrue(self.state.exists())
        self.storage.with_suffix('.fail').unlink()
        self.invoke('--purge-storage')
        self.assertNotIn('snippets', self.content())

    def test_preserve_shared_content(self):
        self.invoke(install=True)
        other = self.snippet.with_name('other.sh')
        other.write_text('keep')
        self.invoke('--purge-storage')
        self.assertEqual(other.read_text(), 'keep')
        self.assertIn('snippets', self.content())
        other.unlink()
        self.invoke(install=True)
        self.invoke('--purge-storage')
        self.assertIn('snippets', self.content())

    def test_cluster_storage_not_modified(self):
        self.invoke(install=True)
        (self.root / 'etc/pve/corosync.conf').touch()
        self.invoke('--purge-storage')
        self.assertIn('snippets', self.content())

    def test_missing_inventory_or_moved_storage(self):
        self.invoke(install=True)
        (self.root / 'etc/pve/lxc').rmdir()
        self.invoke(fail=True)
        self.storage.write_text(json.dumps(dict(self.local, path=str(self.root / 'var/lib'))))
        self.invoke(fail=True)
        self.assertTrue(self.hook.exists())

    def test_legacy_requires_explicit_mode_and_matching_sources(self):
        self.invoke(install=True)
        self.state.unlink()
        self.invoke(fail=True)
        self.invoke('--legacy', '--dry-run')
        self.assertTrue(self.hook.exists())
        self.config.write_text('unknown runtime')
        self.invoke('--legacy', fail=True)
        self.assertTrue(self.snippet.exists())
        shutil.copyfile(self.deploy / 'pve-configure-redroid.py', self.config)
        self.invoke('--legacy')
        self.assertFalse(self.hook.exists())
        self.assertTrue(self.binder.exists() and self.uid.exists())

    def test_version_mismatch_rolls_back_files_and_storage(self):
        self.hook.parent.mkdir(parents=True)
        self.hook.write_text('original')
        (self.deploy / 'VERSION').write_text('0.0.0')
        self.assertIn('version mismatch', self.invoke(install=True, fail=True))
        self.assertEqual(self.hook.read_text(), 'original')
        self.assertEqual(self.content(), set(self.local['content'].split(',')))
        for p in (self.state, self.config, self.snippet, self.binder, self.uid):
            self.assertFalse(p.exists(), p)

    def test_legacy_upgrade_restores_old_version(self):
        self.config.parent.mkdir(parents=True)
        self.config.write_text('original CLI')
        self.config.chmod(0o755)
        version = self.root / 'usr/local/share/redroid-pve/VERSION'
        version.parent.mkdir(parents=True)
        version.write_text('1.2.0\n')
        self.invoke(install=True)
        self.invoke()
        self.assertEqual(version.read_text(), '1.2.0\n')
        self.assertEqual(self.config.read_text(), 'original CLI')
        self.assertEqual(self.config.stat().st_mode & 0o777, 0o755)

    def test_shared_snippet_storage_requires_review(self):
        self.invoke(install=True)
        local = json.loads(self.storage.read_text())
        self.storage.write_text(json.dumps(dict(local, shared=1)))
        self.assertIn('Shared storage', self.invoke(fail=True))
        self.assertTrue(self.state.exists() and self.snippet.exists())

    def test_preserve_config_and_modified_mapping(self):
        self.invoke(install=True)
        settings = self.root / 'etc/redroid/custom.conf'
        settings.parent.mkdir()
        settings.write_text('preserve')
        self.uid.write_text('administrator:100000:65536\n')
        self.invoke('--restore-subids', fail=True)
        self.assertTrue(self.hook.exists())
        self.invoke()
        self.assertEqual(self.uid.read_text(), 'administrator:100000:65536\n')
        self.assertEqual(settings.read_text(), 'preserve')

    def test_uninstaller_rejects_old_installer_which_ignores_arguments(self):
        installer = self.deploy / 'install-hooks.sh'
        installer.write_text('#!/bin/bash\ntouch "' + str(self.root / 'called') + '"\n')
        self.invoke('--dry-run', fail=True)
        self.assertFalse((self.root / 'called').exists())
