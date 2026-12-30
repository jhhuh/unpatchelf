"""Reconcile only generation-owned links inside a writable /etc/ssh."""

import json
import os
from pathlib import Path, PurePosixPath
import sys
import tempfile


def validate_path(name):
    path = PurePosixPath(name)
    if (path.is_absolute() or ".." in path.parts or not path.parts or str(path) != name
            or any(part.startswith("ssh_host_") for part in path.parts)):
        raise ValueError(f"unsafe managed SSH path {name!r}")


def real_directory(path):
    if path.is_symlink() or (path.exists() and not path.is_dir()):
        raise ValueError(f"expected a real directory at {path}")


def reconcile(state, plan):
    real_directory(state)
    ssh = state / "ssh"
    real_directory(ssh)
    record = state / "managed.json"
    version = plan["state_version"]
    old = {}
    if record.is_symlink() or (record.exists() and not record.is_file()):
        raise ValueError("expected a regular ownership record")
    if record.exists():
        previous = json.loads(record.read_text())
        if not isinstance(previous, dict) or previous.get("version") != version:
            raise ValueError("state format changed, explicit migration required")
        old = previous.get("links")
        if not isinstance(old, dict) or not all(isinstance(v, str) for v in old.values()):
            raise ValueError("invalid ownership record")
    new = {}
    directories = {"ssh_config.d", "sshd_config.d"}
    for name, entry in plan["paths"].items():
        if not name.startswith("/etc/ssh/"):
            continue
        rel = name.removeprefix("/etc/ssh/")
        validate_path(rel)
        if entry["kind"] == "directory":
            directories.add(rel)
            continue
        target = entry.get("source", entry.get("target"))
        if (not target or ".." in Path(target).parts or
                not (target.startswith("/nix/store/") or target in plan["paths"])):
            raise ValueError(f"missing configuration target for {name}")
        new[rel] = target

    # Check the complete change before touching the first managed file.
    # An old target can be absent in a new generation, so compare raw links.
    if directories.intersection(old.keys() | new.keys()):
        raise ValueError("managed link conflicts with a required SSH directory")
    for rel in sorted(old.keys() | new.keys() | directories):
        validate_path(rel)
        path = ssh / rel
        for parent in PurePosixPath(rel).parents:
            real_directory(ssh / parent)
        if rel in directories:
            real_directory(path)
        elif rel in old:
            if not path.is_symlink() or os.readlink(path) != old[rel]:
                raise ValueError(f"managed entry changed locally: {path}")
        elif os.path.lexists(path):
            raise ValueError(f"unexpected local file: {path}")

    ssh.mkdir(exist_ok=True)
    for name in sorted(directories):
        (ssh / name).mkdir(parents=True, exist_ok=True)
    for rel in sorted(old.keys() - new.keys()):
        (ssh / rel).unlink()
    for rel, target in sorted(new.items()):
        if old.get(rel) == target:
            continue
        dest = ssh / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
            link = Path(tmp) / "link"
            link.symlink_to(target)
            link.replace(dest)
    with tempfile.TemporaryDirectory(dir=state) as tmp:
        next_record = Path(tmp) / "managed.json"
        next_record.write_text(json.dumps({"version": version, "links": new}, sort_keys=True))
        next_record.replace(record)


if __name__ == "__main__":
    reconcile(Path(sys.argv[1]), json.loads(Path(sys.argv[2]).read_text()))
