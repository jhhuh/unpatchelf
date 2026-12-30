"""Inspect a locked Debian archive without installing it or running its scripts."""

from contextlib import contextmanager
from hashlib import file_digest
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import subprocess
import sys
import tarfile


def relative(name):
    path = PurePosixPath(name)
    if path.is_absolute() or ".." in path.parts:
        raise ValueError(f"unsafe archive path {name!r}")
    return str(path)


def role(name):
    if name.startswith(("usr/lib/systemd/system/", "usr/lib/systemd/user/")):
        return "units"
    if name.startswith(("etc/", "usr/share/openssh/sshd_config", "usr/share/base-passwd/")):
        return "defaults"
    if name.startswith(("usr/lib/sysusers.d/", "usr/lib/tmpfiles.d/", "var/", "run/")):
        return "state"
    return "program"


@contextmanager
def tar_stream(archive, option):
    with subprocess.Popen(["dpkg-deb", option, archive], stdout=subprocess.PIPE) as proc:
        with tarfile.open(fileobj=proc.stdout, mode="r|") as tar:
            yield tar
        # Consume the end-of-archive padding before waiting for dpkg-deb.
        proc.stdout.read()
        if proc.wait() != 0:
            raise ValueError(f"failed to inspect {archive} with {option}")


def unpack(archive, outputs, control=False):
    entries = {}
    option = "--ctrl-tarfile" if control else "--fsys-tarfile"
    with tar_stream(archive, option) as tar:
        for member in tar:
            name = relative(member.name)
            if name == "." and member.isdir():
                continue
            if name in entries or name == ".":
                raise ValueError(f"duplicate or empty path {name}")
            area = "control" if control else role(name)
            dest = outputs[area] / name
            entry = {"kind": "file", "role": area, "mode": f"{member.mode:04o}",
                     "uid": member.uid, "gid": member.gid}
            # Links belong to the composed namespace. Never follow a package
            # link while writing the store, even for a later archive member.
            if member.isdir():
                entry["kind"] = "directory"
            elif member.issym() and not control:
                entry.update(kind="symlink", target=member.linkname)
            elif member.isfile() or (member.islnk() and not control):
                dest.parent.mkdir(parents=True, exist_ok=True)
                if member.islnk():
                    target = relative(member.linkname)
                    if target not in entries or entries[target]["kind"] != "file":
                        raise ValueError(f"unknown hardlink target {target}")
                    entry["hardlink"] = target
                    src = (outputs[entries[target]["role"]] / target).open("rb")
                else:
                    src = tar.extractfile(member)
                with src, dest.open("xb") as out:
                    shutil.copyfileobj(src, out)
                # Nix records only the executable bit. Preserve Debian's
                # requested ownership and modes in the manifest for review.
                dest.chmod(0o755 if member.mode & 0o111 and not control else 0o644)
            else:
                raise ValueError(f"unsupported member {member.name} in {archive}")
            entries[name] = entry
    return entries


def main(package, archive):
    outputs = {k: Path(os.environ[k]) for k in
               ("out", "program", "units", "defaults", "state", "control")}
    for directory in outputs.values():
        directory.mkdir()
    control = unpack(archive, outputs, control=True)
    fields = {}
    for line in (outputs["control"] / "control").read_text().splitlines():
        if line and not line[0].isspace():
            key, value = line.split(":", 1)
            fields[key] = value.strip()
    if fields["Package"] != package or fields["Architecture"] not in ("amd64", "all"):
        raise ValueError(f"wrong package or architecture for {archive}")
    paths = unpack(archive, outputs)
    with open(archive, "rb") as f:
        digest = file_digest(f, "sha256").hexdigest()
    evidence = {
        "package": package, "version": fields["Version"], "architecture": fields["Architecture"],
        "archive": archive, "sha256": digest,
        "outputs": {k: str(p) for k, p in outputs.items() if k != "out"},
        "control": control, "paths": paths,
        "lifecycle_review": sorted(control.keys() & {
            "preinst", "postinst", "prerm", "postrm", "config", "triggers"}),
    }
    (outputs["out"] / "manifest.json").write_text(json.dumps(evidence, sort_keys=True) + "\n")


if __name__ == "__main__":
    main(*sys.argv[1:])
