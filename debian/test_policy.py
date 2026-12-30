"""Fast, network-independent negative tests for the generation policy."""

import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from compose import check_tree, claim, enable, link
from state import reconcile


def plan(*, extra=False, version=1):
    base = {"kind": "file", "source": "/nix/store/example-defaults/sshd_config"}
    paths = {"/etc/ssh/sshd_config": base}
    if extra:
        link(paths, "/etc/ssh/sshd_config.d/60-generation.conf", "/nix/store/example-extra", "B")
    return {"paths": paths, "state_version": version}


class PolicyTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.ssh = self.root / "ssh"
        self.dropin = self.ssh / "sshd_config.d/60-generation.conf"

    def test_rollback(self):
        reconcile(self.root, plan())
        marker = self.ssh / "identity"
        marker.write_text("machine")
        local = self.ssh / "sshd_config.d/90-local.conf"
        local.write_text("# user")
        original = marker.stat().st_ino
        for b in (False, True, True, False):
            reconcile(self.root, plan(extra=b))
            self.assertEqual(self.dropin.is_symlink(), b)
            self.assertEqual(original, marker.stat().st_ino)
            self.assertEqual(marker.read_text(), "machine")
            self.assertEqual(local.read_text(), "# user")
            self.assertFalse(self.ssh.is_symlink())

    def test_reject_new_name_collision_before_any_edits(self):
        reconcile(self.root, plan())
        self.dropin.write_text("local")
        proposed = plan(extra=True)
        proposed["paths"]["/etc/ssh/sshd_config"]["source"] = "/nix/store/changed-default"
        record = (self.root / "managed.json").read_bytes()
        with self.assertRaisesRegex(ValueError, "unexpected local file"):
            reconcile(self.root, proposed)
        self.assertEqual(record, (self.root / "managed.json").read_bytes())
        self.assertEqual(os.readlink(self.ssh / "sshd_config"), "/nix/store/example-defaults/sshd_config")
        self.assertEqual(self.dropin.read_text(), "local")

    def test_reject_changed_owner_on_removal(self):
        reconcile(self.root, plan(extra=True))
        self.dropin.unlink()
        self.dropin.symlink_to("unmanaged")
        with self.assertRaisesRegex(ValueError, "changed locally"):
            reconcile(self.root, plan())
        self.assertEqual(os.readlink(self.dropin), "unmanaged")

    def test_reject_migration_and_key_material(self):
        reconcile(self.root, plan(version=2))
        with self.assertRaisesRegex(ValueError, "migration"):
            reconcile(self.root, plan(version=1))
        tampered = plan(version=2)
        link(tampered["paths"], "/etc/ssh/ssh_host_ed25519_key", "/nix/store/key", "A")
        with self.assertRaisesRegex(ValueError, "unsafe managed"):
            reconcile(self.root, tampered)
        self.assertEqual(json.loads((self.root / "managed.json").read_text())["version"], 2)

    def test_reject_symlink_directory(self):
        self.ssh.mkdir()
        self.dropin.parent.symlink_to(self.root)
        with self.assertRaisesRegex(ValueError, "real directory"):
            reconcile(self.root, plan(extra=True))
        self.assertFalse((self.root / self.dropin.name).is_symlink())

    def test_preflight_reserved_directory(self):
        reconcile(self.root, plan(extra=True))
        invalid = plan()
        link(invalid["paths"], "/etc/ssh/ssh_config.d", "/nix/store/dir", "new")
        with self.assertRaisesRegex(ValueError, "required SSH directory"):
            reconcile(self.root, invalid)
        self.assertTrue(self.dropin.is_symlink())

    def test_reject_invalid_ownership_record(self):
        record = self.root / "managed.json"
        record.write_text('{"version": 1}')
        with self.assertRaisesRegex(ValueError, "ownership record"):
            reconcile(self.root, plan())
        self.assertFalse(self.ssh.exists())
        self.assertEqual(record.read_text(), '{"version": 1}')
        record.unlink()
        record.symlink_to("missing")
        with self.assertRaisesRegex(ValueError, "regular ownership record"):
            reconcile(self.root, plan())
        self.assertTrue(record.is_symlink())

    def test_reject_collisions_before_boot(self):
        paths = {}
        link(paths, "/usr/sbin/sshd", "a", "daemon")
        with self.assertRaisesRegex(ValueError, "conflict at /usr/sbin/sshd"):
            link(paths, "/usr/sbin/sshd", "b", "other")
        for invalid in ("/usr/../etc/file", "//etc/file", "/", "relative"):
            with self.assertRaisesRegex(ValueError, "invalid destination"):
                link(paths, invalid, "value", "other")
        claim(paths, "/usr/sbin/sshd/unreachable", {"kind": "file"})
        with self.assertRaisesRegex(ValueError, "non-directory ancestor"):
            check_tree(paths)

    def test_missing_unit(self):
        with self.assertRaisesRegex(ValueError, "missing vendor unit .*ssh.service"):
            enable({}, "service")


if __name__ == "__main__":
    unittest.main()
