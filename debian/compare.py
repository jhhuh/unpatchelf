"""Check the Debian package contract, policies and offline state transitions."""

from hashlib import file_digest
import json
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory

from state import reconcile


def check(value, reason):
    if not value:
        raise ValueError(reason)


def read(directory, name):
    return json.loads((Path(directory) / name).read_text())


def sha256(path):
    with path.open("rb") as f:
        return file_digest(f, "sha256").hexdigest()


def linkage(path):
    result = subprocess.check_output(
        ["readelf", "-W", "-h", "-d", "-l", "-V", path], text=True)
    return {
        "machine": re.search(r"Machine:\s*(.*)", result)[1],
        "loader": re.findall(r"Requesting program interpreter: (.*?)\]", result),
        "libraries": re.findall(r"\(NEEDED\).*\[(.*)\]", result),
        "versions": sorted(re.findall(r"Name: (\S+)", result)),
        "search": re.findall(r"\((?:RPATH|RUNPATH)\).*\[(.*)\]", result),
    }


def compare(original, rebuilt):
    for key in ["package", "architecture", "version", "control", "paths"]:
        check(original[key] == rebuilt[key], f"Debian package mismatch: {key}")
    binaries, differences = {}, []
    for key in ["paths", "control"]:
        for name, entry in original[key].items():
            if entry["kind"] != "file":
                continue
            left, right = [Path(pkg["outputs"][entry["role"]]) / name for pkg in (original, rebuilt)]
            with left.open("rb") as f:
                elf = f.read(4) == b"\x7fELF"
            if elf:
                contract = linkage(left)
                check(contract == linkage(right), f"ELF linkage changed in {name}")
                binaries[name] = contract
            if sha256(left) != sha256(right):
                check(elf or (key == "control" and name == "md5sums"), f"changed file {name}")
                differences.append(name if key == "paths" else "DEBIAN/" + name)
    check("usr/sbin/sshd" in binaries, "missing daemon")
    return {"version": original["version"], "published_sha256": original["sha256"],
            "rebuilt_sha256": rebuilt["sha256"], "changed_files": differences,
            "verified_linkage": binaries}


def main(first, second, socket, disabled, lifecycle):
    a, b, same, off = [read(p, "plan.json") for p in (first, second, socket, disabled)]
    check(a["packages"] == same["packages"] == off["packages"], "an enablement change rebuilt packages")
    changed = [name for name, pkg in a["packages"].items() if b["packages"][name] != pkg]
    check(changed == ["openssh-server"], f"unexpected package changes {changed}")
    for plan in [a, b, same, off]:
        paths = plan["paths"]
        check("/usr/lib/systemd/system/ssh.service" in paths, "unit disappeared")
        for service, name in (("service", "multi-user.target.wants/ssh.service"),
                              ("socket", "sockets.target.wants/ssh.socket")):
            enabled = ("/etc/systemd/system/" + name) in paths
            check(enabled == (plan["activation"] == service), f"wrong enablement for {name}")
        check(("/etc/systemd/system/sshd.service" in paths) == (plan["activation"] == "service"),
              "incorrect service alias")
        check(not any("/ssh_host_" in path for path in paths), "host keys in generation")
    original, rebuilt = [read(p["packages"]["openssh-server"]["manifest"], "manifest.json")
                         for p in (a, b)]
    report = compare(original, rebuilt)

    reference = json.loads(Path(lifecycle).read_text())
    expected_pam = {"/etc/pam.d/common-" + n for n in
                    ("account", "auth", "password", "session", "session-noninteractive")}
    check(reference["pam_sha256"].keys() == expected_pam, "unexpected reference PAM configuration")
    for step in ("install", "upgrade", "remove", "purge"):
        row = reference[step]
        present = step in ("install", "upgrade")
        retained = step != "purge"
        check(row["daemon"] == present and row["user"] == retained
              and row["registered_with_ucf"] == retained and row["config"] == retained
              and row["original_public_keys"] == retained
              and row["local_dropin"] == (step != "install")
              and row["units"]["ssh.service"] == ("enabled" if retained else "not-found"),
              f"unexpected Debian lifecycle effects after {step}")
    installed = reference["upgrade"]
    check(installed["version"] == original["version"], "different Debian reference version")
    check(installed["matches_template"], "unexpected dpkg configuration")
    check(installed["units"] == {"ssh.service": "enabled", "ssh.socket": "disabled",
                                 "sshd-keygen.service": "enabled"} and a["activation"] == "service",
          "generation A differs from the observed Debian service defaults")
    report["lifecycle"] = {
        "retained_for_review": original["lifecycle_review"],
        "reference_config_manager": "ucf" if installed["registered_with_ucf"] else "unknown",
        "reference_remove_keeps_keys": reference["remove"]["original_public_keys"],
        "reference_purge_removes_keys": not reference["purge"]["host_key_types"],
        "generation_config": "managed link with local drop-ins",
        "generation_key_lifetime": "machine",
        "unmodeled": ["ucf merges", "debconf overrides", "older migrations and diversions",
                      "SysV and runit activation", "service restarts", "removal and purge"],
    }

    with TemporaryDirectory() as tmp:
        state = Path(tmp)
        marker = state / "marker"
        marker.write_text("test")
        reconcile(state, a)
        local = state / "ssh/sshd_config.d/90-local.conf"
        local.write_text("# local")
        for plan in (a, b, a):
            reconcile(state, plan)
            override = state / "ssh/sshd_config.d/60-generation.conf"
            check(override.is_symlink() == (plan is b), "stale or missing override")
            check(local.read_text() == "# local" and marker.read_text() == "test", "state changed")
            template = plan["paths"]["/usr/share/openssh/sshd_config"]["source"]
            check((state / "ssh/sshd_config").resolve() == Path(template), "wrong configuration")
    report.update(runtime_packages=len(a["packages"]), changed_packages=changed,
                  privileged_modes_omitted=a["privileged_modes_omitted"])
    print(json.dumps(report, sort_keys=True, indent=2))


if __name__ == "__main__":
    main(*sys.argv[1:])
