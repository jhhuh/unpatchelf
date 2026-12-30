"""Compose Debian file owners and generate unit enablement from vendor units."""

import json
import os
from pathlib import Path, PurePosixPath
import shutil
import subprocess
import sys
import tempfile


def claim(paths, name, entry):
    path = PurePosixPath(name)
    if path.anchor != "/" or name == "/" or ".." in path.parts or str(path) != name:
        raise ValueError(f"invalid destination {name}")
    if name in paths:
        prior = paths[name]
        if (entry["kind"] == prior["kind"] == "directory"
                and all(entry[k] == prior[k] for k in ("uid", "gid", "mode"))):
            prior["owners"].extend(entry["owners"])
            return
        raise ValueError(f"conflict at {name}: {prior['owners']} vs {entry['owners']}")
    paths[name] = entry


def check_tree(paths):
    for name in paths:
        for parent in PurePosixPath(name).parents:
            if str(parent) in paths and paths[str(parent)]["kind"] != "directory":
                raise ValueError(f"non-directory ancestor {parent} of {name}")


def link(paths, name, target, owner):
    claim(paths, name, {"kind": "symlink", "target": target, "owners": [owner],
                        "mode": "0777", "uid": 0, "gid": 0, "role": "policy"})


def enable(paths, activation):
    chosen = {"service": "ssh.service", "socket": "ssh.socket", "disabled": None}[activation]
    units = "/usr/lib/systemd/system/"
    # systemctl --root must see the actual unit bytes inside its private root.
    # Only the enablement links are transferred to the generation.
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / units[1:]).mkdir(parents=True)
        etc = root / "etc/systemd/system"
        etc.mkdir(parents=True)
        for unit in ("ssh.service", "ssh.socket", "sshd@.service", "sshd-keygen.service",
                     "multi-user.target", "sockets.target"):
            path = units + unit
            if path not in paths or paths[path]["kind"] != "file":
                raise ValueError(f"missing vendor unit {path}")
            shutil.copyfile(paths[path]["source"], root / path[1:])

        def ctl(*args, check=True):
            return subprocess.run(
                ["systemctl", f"--root={root}", "--no-reload", *args],
                env={**os.environ, "SYSTEMD_UNIT_PATH": "/etc/systemd/system:/usr/lib/systemd/system"},
                text=True, stdout=subprocess.PIPE, check=check,
            ).stdout.strip()

        if chosen:
            ctl("enable", chosen, "sshd-keygen.service")
        for unit in ["ssh.service", "ssh.socket"]:
            state = ctl("is-enabled", unit, check=False)
            if state != ("enabled" if chosen == unit else "disabled"):
                raise ValueError(f"{activation}: {unit} unexpectedly {state}")
        for item in sorted(etc.rglob("*")):
            if item.is_symlink():
                link(paths, "/" + str(item.relative_to(root)), os.readlink(item), "ssh activation")


def compose(packages, label, activation, dropin):
    paths, selected, gaps = {}, {}, []
    for package in sorted(Path(packages).iterdir()):
        manifest = json.loads((package / "manifest.json").read_text())
        name = manifest["package"]
        if package.name != name:
            raise ValueError(f"expected {package.name}, found {name}")
        selected[name] = {k: manifest[k] for k in ("version", "sha256", "lifecycle_review")}
        selected[name]["manifest"] = str(package.resolve())
        if name == "libpam-runtime":
            # pam-auth-update loads its questions from the control archive.
            if manifest["control"]["templates"]["kind"] != "file":
                raise ValueError("expected libpam-runtime debconf templates")
            link(paths, "/var/lib/dpkg/info/libpam-runtime.templates",
                 manifest["outputs"]["control"] + "/templates", name)
        for relative, entry in manifest["paths"].items():
            path = "/" + relative
            entry["owners"] = [name]
            if entry["kind"] == "file":
                entry["source"] = manifest["outputs"][entry["role"]] + path
                if int(entry["mode"], 8) & 0o6000:
                    gaps.append(path)
            claim(paths, path, entry)
    # No interactive setup or login console in the unattended test appliance.
    for unit in ("systemd-firstboot.service", "getty.target"):
        link(paths, "/etc/systemd/system/" + unit, "/dev/null", "unattended boot")
    enable(paths, activation)
    # The postinst normally installs this template via ucf. This new machine
    # declares the config explicitly. Existing local files are never adopted.
    link(paths, "/etc/ssh/sshd_config", paths["/usr/share/openssh/sshd_config"]["source"],
         "OpenSSH configuration")
    if dropin:
        link(paths, "/etc/ssh/sshd_config.d/60-generation.conf", dropin, "OpenSSH override")
    if "/usr/bin/mawk" in paths:
        link(paths, "/etc/alternatives/awk", "/usr/bin/mawk", "awk alternative")
        link(paths, "/usr/bin/awk", "/etc/alternatives/awk", "awk alternative")
    check_tree(paths)
    return {
        "generation": label, "activation": activation, "state_version": 1,
        "packages": selected, "paths": paths, "privileged_modes_omitted": sorted(gaps),
        "machine_state": ["/etc/machine-id", "/etc/ssh/ssh_host_*", "/var/lib/debian-lab"],
        "ephemeral": ["/run", "/tmp", "/var/cache"],
    }


if __name__ == "__main__":
    print(json.dumps(compose(*sys.argv[1:]), sort_keys=True, indent=2))
