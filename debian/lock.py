"""Resolve the signed, immutable Trixie indexes with the flake's APT, offline."""

import hashlib
import json
import lzma
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


def run(*args):
    return subprocess.check_output(args, text=True)


def records(index):
    # Debian control records may contain continued fields. Split on a
    # blank line rather than assuming field order, size or total line count.
    with open(index, encoding="utf-8") as f:
        row = {}
        for line in f:
            if line == "\n":
                if row:
                    yield row
                row = {}
            elif line.startswith((" ", "\t")):
                row[key] += "\n" + line.strip()
            else:
                key, value = line.split(":", 1)
                row[key] = value.strip()
        if row:
            yield row


def resolve(*request):
    result = run("apt-get", "--simulate", "--no-install-recommends", *request)
    selected = dict(re.findall(r"^Inst ([a-z0-9+.-]+) \((\S+) ", result, re.M))
    if not selected or len(selected) != result.count("\nInst ") or "\nRemv " in result:
        raise ValueError(f"unexpected APT plan for {request[0]}")
    return selected


def make_lock(root, keyring, release, binaries, sources):
    os.environ["LC_ALL"] = "C"
    run("gpgv", "--keyring", keyring, release)
    metadata = Path(release).read_text()
    if "\nCodename: trixie\n" not in metadata:
        raise ValueError("expected Debian trixie")

    for directory in ["etc/empty", "lists/partial", "cache/archives/partial", "log"]:
        (root / directory).mkdir(parents=True)
    (root / "status").touch()
    config = root / "apt.conf"
    config.write_text(f"""
APT::Architecture "amd64";
APT::Architectures {{ "amd64"; }};
APT::System "Debian dpkg interface";
Dir::Etc "{root}/etc/";
Dir::Etc::Parts "empty";
Dir::Etc::Main "-";
Dir::Etc::sourceparts "empty";
Dir::Etc::preferencesparts "empty";
Dir::State "{root}/";
Dir::State::status "{root}/status";
Dir::Cache "{root}/cache/";
Dir::Log "{root}/log/";
Dir::Bin::dpkg "{shutil.which('dpkg')}";
Debug::NoLocking "true";
""")
    os.environ["APT_CONFIG"] = str(config)
    prefix = "deb.debian.org_debian_dists_trixie_"
    (root / "etc/sources.list").write_text(
        "deb https://deb.debian.org/debian trixie main\n"
        "deb-src https://deb.debian.org/debian trixie main\n"
    )
    shutil.copyfile(release, root / "lists" / (prefix + "InRelease"))

    def index(path, relative):
        digest = hashlib.sha256(Path(path).read_bytes()).hexdigest()
        if not re.search(rf"^ {digest}\s+\d+ {re.escape(relative)}\.xz$", metadata, re.M):
            raise ValueError(f"unsigned or changed index {relative}")
        target = root / "lists" / (prefix + relative.replace("/", "_"))
        with lzma.open(path) as src, target.open("wb") as out:
            shutil.copyfileobj(src, out)
        return target

    packages = index(binaries, "main/binary-amd64/Packages")
    source_index = index(sources, "main/source/Sources")
    runtime = resolve("install", "?essential", "systemd-sysv", "openssh-server",
                      "nix-bin", "iproute2", "procps", "kmod", "python3")
    build_deps = resolve("-Ppkg.openssh.nognome,noudeb", "build-dep", "openssh")
    build = resolve("install", "?essential", "build-essential", "fakeroot", *sorted(build_deps))
    # Use the kernel and static busybox as inputs to a custom initramfs.
    # They are never configured in the target root.
    boot = resolve("install", "linux-image-amd64", "busybox-static")
    boot = {n: v for n, v in boot.items()
            if n == "busybox-static" or re.fullmatch(r"linux-image-[0-9].*-amd64", n)}
    if len(boot) != 2:
        raise ValueError(f"unexpected boot inputs {boot}")
    wanted = runtime | build | boot
    selected = {}
    for row in records(packages):
        name = row["Package"]
        if name in wanted and row["Version"] == wanted[name]:
            if name in selected or row["Architecture"] not in ("amd64", "all"):
                raise ValueError(f"ambiguous selection {name}")
            selected[name] = [row["Filename"], row["SHA256"]]
    if selected.keys() != wanted.keys():
        raise ValueError(f"missing binary packages {wanted.keys() - selected.keys()}")
    source = next(r for r in records(source_index)
                  if r["Package"] == "openssh" and r["Version"] == runtime["openssh-server"])
    source_files = {}
    for line in source["Checksums-Sha256"].strip().splitlines():
        digest, _, name = line.split()
        source_files[name] = [f"{source['Directory']}/{name}", digest]

    # One archive per line keeps version and hash changes easy to review.
    groups = {"runtime": sorted(runtime), "build": sorted(build), "boot": sorted(boot)}
    print("{")
    for key, names in groups.items():
        print(f'  "{key}": {json.dumps(names)},')
    for key, rows in [("sources", source_files), ("archives", selected)]:
        print(f'  "{key}": {{')
        print(",\n".join(f"    {json.dumps(k)}: {json.dumps(rows[k])}" for k in sorted(rows)))
        print("  }" + ("," if key == "sources" else ""))
    print("}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        make_lock(Path(tmp), *sys.argv[1:])
