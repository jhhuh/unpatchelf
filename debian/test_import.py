"""Check the archive boundary on a tiny real .deb without installing it."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest


class ImportTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        pkg = self.root / "pkg"
        self.outputs = {role: self.root / role for role in
                        ("out", "control", "program", "units", "defaults", "state")}
        self.archive = self.root / "demo.deb"

        def write(name, text, mode=0o644):
            file = pkg / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(text)
            file.chmod(mode)
            return file

        write("DEBIAN/control", "Package: demo\nVersion: 1\nArchitecture: amd64\n"
              "Maintainer: Test <test@example.invalid>\nDescription: fixture\n")
        write("DEBIAN/postinst", "#!/bin/sh\nexit 17\n", 0o755)
        write("DEBIAN/conffiles", "/etc/demo.conf\n")
        write("etc/demo.conf", "setting=1\n")
        write("usr/lib/systemd/system/demo.service", "[Service]\nExecStart=/usr/bin/demo\n")
        write("usr/lib/sysusers.d/demo.conf", "u demo -\n")
        binary = write("usr/bin/demo", "#!/bin/sh\nexit 0\n", 0o755)
        binary.with_name("demo-alias").symlink_to("demo")
        binary.with_name("demo-copy").hardlink_to(binary)
        subprocess.run(["dpkg-deb", "--build", "--root-owner-group", pkg, self.archive],
                       check=True, stdout=subprocess.DEVNULL)

    def run_import(self, name):
        return subprocess.run(
            [sys.executable, Path(__file__).with_name("import.py"), name, self.archive],
            env=os.environ | self.outputs, capture_output=True, text=True,
        )

    def test_split_and_provenance(self):
        process = self.run_import("demo")
        self.assertEqual(process.returncode, 0, process.stderr)
        data = json.loads((self.outputs["out"] / "manifest.json").read_text())
        self.assertEqual(data["sha256"], hashlib.sha256(self.archive.read_bytes()).hexdigest())
        self.assertEqual(data["archive"], str(self.archive))
        self.assertEqual(data["lifecycle_review"], ["postinst"])
        self.assertEqual(data["control"]["postinst"]["mode"], "0755")
        self.assertFalse(os.access(self.outputs["control"] / "postinst", os.X_OK))
        self.assertEqual((self.outputs["control"] / "conffiles").read_text(), "/etc/demo.conf\n")
        for role, name in (("program", "usr/bin/demo"), ("defaults", "etc/demo.conf"),
                           ("units", "usr/lib/systemd/system/demo.service"),
                           ("state", "usr/lib/sysusers.d/demo.conf")):
            self.assertEqual(data["paths"][name]["role"], role)
            self.assertEqual(Path(data["outputs"][role]), self.outputs[role])
            self.assertTrue((self.outputs[role] / name).is_file())
        self.assertEqual(data["paths"]["usr/bin/demo-alias"]["target"], "demo")
        self.assertEqual(data["paths"]["usr/bin/demo-copy"]["hardlink"], "usr/bin/demo")
        directory = self.outputs["program"] / "usr/bin"
        self.assertFalse(os.path.lexists(directory / "demo-alias"))
        self.assertEqual((directory / "demo-copy").read_bytes(), (directory / "demo").read_bytes())

    def test_refuse_wrong_package(self):
        process = self.run_import("another")
        self.assertNotEqual(process.returncode, 0)
        self.assertIn("wrong package or architecture", process.stderr)
        self.assertFalse((self.outputs["out"] / "manifest.json").exists())


if __name__ == "__main__":
    unittest.main()
