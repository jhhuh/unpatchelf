#!/bin/sh
# Reference only. The guest has no NIC, no host mounts and no running
# service manager. policy-rc.d inhibits starting services during installation.
set -eu
python3 - <<'PY'
from pathlib import Path
from hashlib import sha256
import json
import pwd
import subprocess


def check(ok, message):
    if not ok:
        raise RuntimeError(message)


def run(*args, required=True):
    result = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if required and result.returncode:
        raise RuntimeError(f"{args}: {result.stderr[-1500:]}")
    return result.stdout.strip()


def public_keys():
    # This value stays in the disposable guest. Report only the comparison.
    return {p.name: p.read_bytes() for p in ssh.glob("ssh_host_*_key.pub")}


def snapshot(step):
    try:
        pwd.getpwnam("sshd")
        account = True
    except KeyError:
        account = False
    config = ssh / "sshd_config"
    template = Path("/usr/share/openssh/sshd_config")
    keys = public_keys()
    private = {p.name for p in ssh.glob("ssh_host_*_key")}
    check(private == {name.removesuffix(".pub") for name in keys},
          f"{step}: private and public host key sets differ")
    units = {name: run("systemctl", "--root=/", "is-enabled", name, required=False)
             for name in ("ssh.service", "ssh.socket", "sshd-keygen.service")}
    ucf = Path("/var/lib/ucf/registry")
    rows[step] = {
        "version": run("dpkg-query", "-W", "-f=${Version}", "openssh-server", required=False),
        "daemon": Path("/usr/sbin/sshd").is_file(),
        "user": account,
        "units": units,
        "config": config.is_file(),
        "matches_template": (config.read_bytes() == template.read_bytes()
                             if config.is_file() and template.is_file() else None),
        "registered_with_ucf": ucf.exists() and "/etc/ssh/sshd_config" in ucf.read_text(),
        "local_dropin": local.exists() and local.read_text() == "# machine-owned\n",
        "host_key_types": sorted(keys),
        "original_public_keys": bool(keys) and keys == first,
    }
    print("Observed", step, units, flush=True)


def install(directory):
    files = sorted(Path("/inputs", directory).glob("*.deb"))
    check(len(files) == 3, "missing Debian archive")
    run("dpkg", "--install", *files)
    check(not run("dpkg", "--audit"), "incomplete package configuration")


rows = {}
ssh = Path("/etc/ssh")
local = ssh / "sshd_config.d/90-local.conf"
first = {}
snapshot("before")
install("previous")
first = public_keys()
check(first, "no host keys were created")
snapshot("install")
local.write_text("# machine-owned\n")
install("current")
snapshot("upgrade")
rows["pam_sha256"] = {str(path): sha256(path.read_bytes()).hexdigest()
                      for path in Path("/etc/pam.d").glob("common-*")}
run("dpkg", "--compare-versions", rows["install"]["version"], "lt", rows["upgrade"]["version"])
check(rows["upgrade"]["original_public_keys"], "upgrade changed SSH identity")
check(rows["upgrade"]["matches_template"], "the template differs from first-install defaults")
check(rows["upgrade"]["units"]["ssh.service"] == "enabled", "unexpected Debian activation default")
run("dpkg", "--remove", "openssh-server")
snapshot("remove")
run("dpkg", "--purge", "openssh-server")
snapshot("purge")
check(rows["remove"]["config"] and rows["remove"]["original_public_keys"], "removal lost state")
check(not rows["purge"]["config"] and not rows["purge"]["host_key_types"], "purge left state")
check(rows["purge"]["local_dropin"], "purge removed a machine-owned file")
Path("/persist/result").write_text(json.dumps(rows, indent=2, sort_keys=True) + "\n")
PY
