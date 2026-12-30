# Booting Debian generations from the Nix store

**Can a Debian machine roll back the code and configuration of a service while keeping its identity?** This experiment boots two Debian 13 generations on one virtual machine, using the same kernel, initramfs and state disk. Generation A runs Debian's published OpenSSH package. B runs a rebuild from Debian source. A second boot of A restores the original daemon and logging policy.

The [converter](../README.md#install-and-try-it) gives a Debian installation a program built by Nix. This experiment gives Nix responsibility for assembling the installation itself. Debian supplies the package set, binaries, source recipes, service units and defaults. Nix keeps immutable outputs, selects the files in a generation and records which outputs it needs. The machine owns its secrets and persistent data.

## Try it

Use an x86_64 Linux host with Nix flakes. These commands do not install Debian on the host. All guests have a serial console, two virtual disks, a random number device and **no network interface apart from loopback**. No host directory, SSH agent or key is passed into the VMs.

```sh
nix build .#debian-system -o result-debian-system
nix run .#debian-rollback
```

A first build downloads pinned inputs, runs a source build and records a reference Debian installation in separate disposable guests. Each guest uses two virtual CPUs and up to 2 GiB of RAM. Nix can run several builds concurrently. Use `--max-jobs 1` on a constrained machine. KVM speeds up the VMs when available. Software emulation is considerably slower. Once the dependencies are realized, repeat the checks offline.

```sh
nix build --offline --builders '' .#debian-rollback-check --no-link -L
nix run --offline --builders '' .#debian-rollback -- --tcg
```

The first command is a cacheable Nix check. The second runs the three boots again with software emulation. The switch affects the rollback runner. Nix may already have built the images using KVM. The [runner](../debian/rollback.sh) makes a fresh 96 MiB ext4 disk per invocation, reuses it between boots and deletes it on exit.

| Boot | Server | Unit enabled at boot | Effective logging | Expected observation |
| --- | --- | --- | --- | --- |
| A | Published | `ssh.service` | `INFO` | The service starts directly. Debian generates the host keys. |
| B | Rebuilt | `ssh.socket` | `VERBOSE` | The daemon is initially inactive. A loopback SSH handshake starts it. |
| A again | Published | `ssh.service` | `INFO` | The original executable returns. B's configuration file is gone. |

The [guest check](../debian/verify.sh) compares the server's advertised Ed25519 key with the public key on disk. It checks private key permissions, the service account, `/run/sshd`, effective settings, the process's actual executable and the Nix registrations. Each boot creates an unprivileged user and a fresh SSH key inside the guest. A session with strict host key checking runs `id` and reads the selected activation mode over loopback. The client key and account disappear at shutdown.

The runner compares all three public host key identities, the machine ID, a random persistent marker and the daemon across boots. A machine-owned `90-local.conf` must remain intact. It also compares the five common PAM files with those generated during an independent Debian installation. [Checking shell effects](shell-effects.md) explains how a successful handshake initially concealed a broken login.

## Inspect the result

```sh
cat result-debian-system/comparison.json
cat result-debian-system/lifecycle.json
nix develop .#debian-system -c bash -eu -c '
  gen=$(realpath result-debian-system/generation-a)
  nix-store --query --requisites "$gen" | grep trixie-openssh-server
'
```

The result directory is a set of links to the exact Nix outputs used in the test.

| Entry | Contents |
| --- | --- |
| `boot/` | Debian's signed amd64 kernel image and a small common initramfs |
| `image-a`, `image-b` | Read-only SquashFS system disks with a conventional Debian path view and a real Nix store |
| `generation-a/plan.json`, `generation-b/plan.json` | Package digests, paths, file kinds, ownership claims, requested modes, store targets, state format and lifecycle files to review |
| `trixie-amd64.json` | The APT selection and per-file hashes, reproduced from signed archive indexes |
| `comparison.json` | Published versus rebuilt package changes, checked ELF linkage, omitted privileged modes and unresolved lifecycle effects |
| `lifecycle.json` | Observations from installation, upgrade, removal and purge in a separate guest, including hashes of its common PAM policy files |

Inspect one Debian path and the evidence behind it.

```sh
nix develop .#debian-system -c python3 - <<'PY'
import json
from pathlib import Path
plan = json.loads(Path("result-debian-system/generation-a/plan.json").read_text())
entry = plan["packages"]["openssh-server"]
source = json.loads((Path(entry["manifest"]) / "manifest.json").read_text())
print(source["version"], source["sha256"])
print(source["outputs"])
print(source["lifecycle_review"])
for name in ["/usr/sbin/sshd", "/usr/lib/systemd/system/ssh.service", "/etc/ssh/sshd_config"]:
    print(name, plan["paths"][name])
PY
```

A plan is useful on its own. From this checkout, ask Nix to use the published package with the socket policy.

```sh
plan=$(nix build --impure --expr '
  (builtins.getFlake (toString ./.)).lib.mkDebianGeneration {
    label = "inspect";
    activation = "socket";
    openssh = "published";
    verbose = true;
  }
' --no-link --print-out-paths)
cat "$plan/activation"
```

Here `--impure` lets Nix locate the working checkout. The [generation function](../debian/default.nix) uses the same locked inputs. `activation` accepts `service`, `socket` and `disabled`. `openssh` accepts `published` and `rebuilt`. Omitting `verbose` keeps Debian's default. This small interface emits a plan for one service. The automated boot images have their own verification units for the specific A and B policies.

## Where the package definitions come from

```text
Debian signed indexes
       ├── APT runtime selection ── published .deb ──────────────┐
       ├── APT build selection + source ── build VM ── .deb ─────┤
       └── kernel + BusyBox ── shared boot files                 │
                                                                  ▼
                     Nix package outputs ◄── same archive importer
                                │
              unit policy + configuration + path ownership checks
                                │
                generation manifest and registered Nix closure
                                │
              read-only system disk + private machine state disk
```

### Lock the package universe

[archive.nix](../debian/archive.nix) pins Debian 13.8, `trixie/main` for amd64, using the [Debian snapshot archive](https://snapshot.debian.org/archive/debian/20261122T120000Z/). [lock.py](../debian/lock.py) checks the signed `InRelease` using a pinned Debian archive keyring and verifies the hashes of `Packages.xz` and `Sources.xz`. It runs [APT](https://manpages.debian.org/trixie/apt/apt-get.8.en.html) against those indexes with a private empty dpkg status file and no recommended packages. The runtime starts with the essential packages, systemd, OpenSSH, Nix, Python and a few system tools. A second resolution covers the source build.

The checked-in [lock](../debian/trixie-amd64.json) contains 170 runtime packages, 204 source-build inputs and two boot packages. The groups overlap. Each archive has its own SHA-256. Ordinary builds use these hashes, with a mirror and the snapshot as download locations. The comparison check regenerates the lock and requires byte equality. This stronger check is specific to the system lab. The CLI's Bookworm mirror resolver has its own [trust model](cli.md#mirrors-and-cache).

Resolving a whole set first allows circular runtime dependencies. A library and its reverse dependency can be imported independently, then meet in a generation. Reconstructing a distribution's build bootstrap graph is a separate problem.

### Follow both routes to OpenSSH

The published input is [Debian's openssh-server](https://packages.debian.org/trixie/openssh-server) `1:10.0p1-7+deb13u4`. The source route uses the matching `.dsc`, upstream source and Debian packaging from the signed Sources index. That index authenticates the file hashes. The builder lacks an individual uploader keyring, so `dpkg-source` can warn that it cannot independently verify the inline `.dsc` signature.

[task.nix](../debian/task.nix) makes a disposable Debian userspace from locked packages. The [bootstrap](../debian/bootstrap.sh) runs dpkg inside that guest. It relaxes pre-dependency ordering during the initial unpack, requires successful configuration and a clean `dpkg --audit`, and inhibits service startup. Only the designated result file comes back from the guest. Neither the importer nor the deployed generation runs those maintainer scripts.

[rebuild.sh](../debian/rebuild.sh) runs `dpkg-buildpackage` with Debian's `pkg.openssh.nognome` and `noudeb` profiles. The recipe runs its unit, compatibility, key-generation and configuration checks. Multiple clean builds here produced the same archive. The official and locally built artifacts differed.

| SHA-256 | Published | Rebuilt |
| --- | --- | --- |
| `openssh-server.deb` | `b4a02524fd2b…` | `be021d1e37fe…` |
| `/usr/sbin/sshd` | `379c5c895b27…` | `06280f36363c…` |

[compare.py](../debian/compare.py) checks the file lists, modes, ownership, link targets, controls, unit files, configuration and ELF requirements. The differing files were `sshd`, `sshd-auth`, `sshd-session` and `DEBIAN/md5sums`. The machine, interpreter, ordered needed libraries, search paths and version names matched. These comparisons and the boot test establish compatibility for the exercised path. They cannot establish equivalence of all behavior.

### Give files explicit owners

The [importer](../debian/import.py) reads both [dpkg-deb tar streams](https://manpages.debian.org/trixie/dpkg/dpkg-deb.1.en.html). It separates regular files into real Nix outputs. The manifest retains the original archive path and hash, requested Debian modes, owners, symlink text and hardlink evidence. Package links are materialized in the composed filesystem, so a link can reach a different package.

| Output | Example for OpenSSH | Role |
| --- | --- | --- |
| `out` | `manifest.json` | Identity, path claims, archive and output references |
| `program` | `usr/sbin/sshd`, `usr/lib/openssh/sshd-session` | Executable and supporting data |
| `units` | `usr/lib/systemd/system/ssh.service` and `ssh.socket` | Vendor units copied byte for byte |
| `defaults` | `usr/share/openssh/sshd_config` and `etc/default/ssh` | Configuration sources |
| `state` | `usr/lib/sysusers.d/openssh-server.conf` and `usr/lib/tmpfiles.d/openssh-server.conf` | Account and filesystem declarations |
| `control` | `control`, `conffiles`, `postinst` and other scripts | Lifecycle evidence for review |

A Nix store object records the executable bit and is immutable. It cannot express every original Debian permission as a simple link. The report identifies 11 privileged executables whose setuid or setgid bits this prototype omits. Hardlinked files can become independent files with identical bytes. A production system needs a reviewed representation for each special case, including capabilities, ACLs and non-root ownership.

[Composition](../debian/compose.py) merges compatible shared directory declarations and refuses conflicting files or a path below a non-directory. It applies one explicit `awk` alternative. It does not implement general alternatives or diversions. For each service policy it asks [`systemctl --root`](https://manpages.debian.org/trixie/systemd/systemctl.1.en.html) to read Debian's own install sections in a staging root. It verifies the selected states and records the resulting links. The socket policy omits the `sshd.service` alias. Enabling the vendor key generator can mention that missing alias because its install section lists both names.

The program and service definitions are independent outputs. A change to activation alone leaves all 170 package manifests identical. Literal paths in a unit, such as `ExecStart=/usr/sbin/sshd`, cannot by themselves retain a Nix dependency. The plan explicitly references the selected store outputs. This first design retains the whole package set, including evidence. Narrowing that set requires proof that the omitted files and helpers are unnecessary.

## What changes at boot

[boot.nix](../debian/boot.nix) extracts kernel `6.12.117+deb13-amd64`, selects its storage and filesystem modules and builds a BusyBox initramfs. [image.nix](../debian/image.nix) copies the actual Nix closure to its original store paths and carries its registration data alongside the Debian filesystem view. The [initramfs](../debian/init) mounts the selected disk read-only. It gives `/etc`, `/var`, `/tmp`, `/root` and `/nix/var` fresh writable overlays. The separate ext4 disk holds persistent data.

[Activation](../debian/start.sh) seeds account files from Debian's `base-passwd` templates, sets up the loader cache and reconciles managed links. Debian's own `nix-store --load-db` imports the closure. Registration uses a temporary physical store directory because the writable local store implementation tries to remount the payload writable. The logical store path stays `/nix/store`. The script then seals the database read-only and enables Nix 2.26's experimental [read-only local store](https://nix.dev/manual/nix/2.26/store/types/local-store) for queries. The guest profile and GC root point at the chosen generation. Debian systemd becomes PID 1.

An SSH session also needs the shared authentication configuration. The plan links the debconf templates from the `libpam-runtime` control output into `/var/lib/dpkg/info/`. The start script checks that the common PAM files are absent in the fresh overlay, then calls Debian's [pam-auth-update](https://manpages.debian.org/trixie/libpam-runtime/pam-auth-update.8.en.html) with the first-install options. A pre-existing common file or symlink fails this step. Applying this rule to a machine with a persistent, administrator-edited PAM configuration would require a migration policy.

| Path | Owner and lifetime |
| --- | --- |
| `/usr/sbin/sshd` | Generation link into the program output |
| `/usr/lib/systemd/system/ssh.service` | Generation link into the vendor units output |
| `/etc/systemd/system/*.wants/` | Enablement selected for this generation |
| `/etc/ssh` | Bind mount of a real writable directory. Debian's first-boot generator checks that it is writable and is not a symlink |
| `/etc/ssh/sshd_config` | A generation link to the vendor template |
| `/etc/ssh/sshd_config.d/60-generation.conf` | Managed link only in B |
| `/etc/ssh/sshd_config.d/90-local.conf` | Local file created on the first boot to detect accidental replacement |
| `/etc/ssh/ssh_host_*` | Secrets and public keys generated on the guest. Private files stay on its state disk |
| `/etc/machine-id` | Generated on the first boot and restored on subsequent boots |
| `/etc/pam.d/common-*` | Generated on the fresh overlay from Debian's profiles. SHA-256 checked against the reference installation |
| `/run/labuser`, `/run/guest-key` | Disposable SSH client home and private key, only for the login check |
| `/var/lib/debian-lab` | Persistent directory containing the test marker |
| `/run/sshd` | Created by the vendor unit's `RuntimeDirectory`. Runtime files disappear at shutdown |

The [reconciler](../debian/state.py) records the exact links it owns. Before changing one, it checks all old and new paths. A link to a previous store object may now be dangling, so the check compares the literal target. A pre-existing unmanaged file, altered link, symlinked directory or incompatible state version stops the transition. Machine host keys are excluded from the managed set. The reconciler removes stale managed links, creates the new ones and replaces the ownership record.

Each link replacement is atomic. A power loss across the whole update could leave a partial transition. The prototype detects mismatches on the next boot and requires recovery. A complete switch protocol would journal the intended change, recover interrupted operations and separately validate data migrations before committing. Reverting an executable cannot reverse a database migration.

This is a reboot-based experiment. QEMU selects the system disk for each boot. The previous disk remains available to the host. The guest sees one active profile. Live switching, a bootloader menu and multi-generation garbage collection on a deployed machine require additional work.

## Compare Debian's installation effects

[Debian maintainer scripts](https://www.debian.org/doc/debian-policy/ch-maintainerscripts.html) can change a machine in ways that file extraction cannot express. To measure those effects, [the reference task](../debian/lifecycle.sh) boots another guest, installs the three OpenSSH packages from [Debian 13.2](https://snapshot.debian.org/archive/debian/20251229T000000Z/) and upgrades them to the 13.8 versions. The other packages are held at 13.8. It then removes and purges only the server. The VM has no external network, and `policy-rc.d` inhibits service startup. This measures dpkg transitions and offline unit state. The other VM test measures actual service execution.

| Observation | Install `1:10.0p1-7` | Upgrade to `1:10.0p1-7+deb13u4` | Remove | Purge |
| --- | --- | --- | --- | --- |
| Daemon present | Yes | Yes | No | No |
| `sshd` account present | Yes | Yes | Yes | No |
| Config registered with `ucf` | Yes | Yes | Yes | No |
| Original host keys | Created | Preserved | Preserved | Removed |
| `systemctl --root=/ is-enabled ssh.service` | enabled | enabled | enabled | not-found |
| Local drop-in | Created after this step | Present | Present | Present |

The removal result is particularly useful. An enablement record can outlive the daemon. Presence of a package, enablement of a unit and an active process must be checked separately. The test also found that the untouched configuration matched Debian's template. That justifies a managed link for this fresh machine. Existing installations may have local edits and `ucf` history.

Generation rollback preserves identity. Purge is an explicit destructive administrative decision. The lab implements no purge operation on the generation's persistent disk. The [comparison](../debian/compare.py) lists effects still requiring review. These include configuration merges, debconf overrides, older upgrade migrations, diversions, runit and SysV activation, restart policy and cleanup. A successful test on two versions cannot settle arbitrary script behavior. The reference result contains names, versions, booleans and hashes of the common PAM files. No key bytes or fingerprints are exported in it.

## What the tests establish

- [Importer tests](../debian/test_import.py) build a tiny Debian package, check the six outputs and archive provenance, and reject a mismatched package name. [Policy tests](../debian/test_policy.py) cover missing units, path conflicts, damaged ownership records, forbidden key paths, incompatible state formats and repeated reconciliation. Both run in `nix flake check`.
- `nix build .#debian-compare --no-link` checks actual package paths, linkage and the reference lifecycle. It also tests service, socket and disabled plans over the same imports.
- `nix build .#debian-rollback-check --no-link -L` boots real images on an isolated disk. Use `--rebuild` for a fresh Nix run or `nix run .#debian-rollback` for a fresh state volume every time.
- `nix build .#debian-rebuilt-ssh --no-link --rebuild` repeats the Debian source build and asks Nix to compare its output.

On the development host the full boot test passed with KVM and with QEMU software emulation. The pinned kernel logged `CPA detected W^X violation` during module loading on all three KVM boots. The guest reads the kernel log so the runner can report this even with a quiet console. The warning remains unresolved. It did not appear under software emulation. No guest kernel protections were disabled. Treat this as a research image and evaluate a supported, updated kernel before deployment.

## Next decisions

1. **Make scope explicit for each service.** Pick a service with persistent application data. Model which user and directory own it and what a new version may change. Exercise both compatible and incompatible rollback.
2. **Extend package semantics.** Read-only package queries should describe the selected manifest and distinguish it from a configured dpkg database. A user request to install software should normally produce a new locked plan and bootable generation. The current image provides neither a populated live dpkg database nor in-place package upgrades.
3. **Check lifecycle claims independently.** Compare more scripted transitions with observed effects and retain unrecognized steps as review items. A shell semantics project could later supply a checker with source locations, preconditions and filesystem effects. Booting this image does not require general shell inference.
4. **Rebuild more of Debian from source.** The reference build uses Debian's own build dependencies. Comparing a restricted build with Nix-provided tools is useful when packaging behavior can be checked against this baseline. Treat toolchain differences, generated files and package boundaries as evidence to inspect.
5. **Separate deployment from the test harness.** Add a boot selector, signed update policy, explicit migration and recovery plans, durable user accounts and coverage for interactive and networked sessions before treating the design as a deployable OS. The prototype is limited to one amd64 machine definition and one service family.
