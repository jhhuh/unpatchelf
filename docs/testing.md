# Testing and release verification

Run the Debian checks from the repository root on Linux. [AGENTS.md](../AGENTS.md) lists the development commands and review conventions. Keep `flake.lock` fixed when comparing results. For the standalone macOS experiment, see the [Homebrew checks](homebrew.md#reproduce-the-checks).

## Offline checks

```sh
nix develop -c nu tests/test_elf.nu
nix flake check
nix flake check --offline --builders ''
nix build
nix build .#debian-demo -o result-debian
nix build .#debian-demo --no-link --rebuild
nix run . -- --help
```

The initial realization can fetch the pinned toolchain. The check derivations need neither network access nor a nested Nix daemon. The explicit offline invocation also disables remote builders and assumes the dependencies are already in the store.

The flake exposes `hello` from the locked nixpkgs, generates deterministic gzip indexes for both architectures with `gzip -n`, and gives tests a temporary home and cache. A private local Nix database is initialized from the pinned closure registration so the real `nix-store -qR` works inside the sandbox. The packaged CLI tests remove host tools from PATH and build from another directory. Expected negative tests exercise a damaged gzip stream and an invalid destination. Check the test exit status even when those diagnostics appear.

To exercise the CLI with the fixture mirror, use the environment supplied by the flake.

```sh
nix develop -c bash -eu -c '"$UNPATCHELF" package "$HELLO" -t bookworm --mirror "$TEST_MIRROR" -o fixture.deb'
```

| Tests in `tests/` | Evidence |
| --- | --- |
| `test_arch.nu`, `test_elf.nu` | Both machine mappings, parser fixtures, real static and shared ELF files, missing SONAME and interpreter |
| `test_analyze.nu`, `test_nix_closure.nu` | Source paths, file versus directory classification, closure lookup, non-UTF8 references, malformed and mixed inputs, schema errors |
| `test_contents.nu`, `test_resolve.nu` | Compressed indexes, qualified providers, cache isolation and rollback, glibc ordering across binaries, missing libraries and warning behavior |
| `test_build.nu` | Control metadata, FHS mapping, relative links, static and dynamic patching, missing inputs, cleanup |
| `test_locale.nu` | Exact read-only gettext path, writable and embedded lookalikes, file size and repeat relocation |
| `test_library.nu` | SONAME link and exact filename, local provider validation, symbol additions and removals, version order, detached client rebuild |
| `test_integration.nu` | CLI exit status and streams, both input modes, wrapper warning and failure, `ar` and `tar` members, `dpkg-deb` inspection, root ownership, executable mode, interpreter, RUNPATH and byte equality |

## Live and Debian tests

These opt-in apps exercise the packaged CLI with an isolated cache.

```sh
nix run .#mirror
nix run .#debian
nix run .#integration
```

| App | Indexes | Runtime test |
| --- | --- | --- |
| `mirror` | Live Bookworm main | Compare the staged and direct archives and inspect metadata |
| `debian` | Compressed fixtures | Install and run both input modes |
| `integration` | Live Bookworm main | Compare, inspect, install and run both modes |

The last two apps use Podman and `docker.io/library/debian:bookworm-slim`. Configure rootless container support on the host. The apps prefer the host Podman installation and include a flake fallback. Only the initial image pull needs registry access. The live indexes and container image stay outside the sandboxed checks.

Each container runs without networking or a Nix store. [verify.sh](../tests/verify.sh) installs both Hello packages separately and checks the C greeting and version. It overrides the slim image's catalog exclusion for the test. Full Hello must also print the exact French, German and Korean greetings. Single-file Hello has no catalogs and falls back to English.

[verify-libraries.sh](../tests/verify-libraries.sh) compares the [demo archives](debian-libraries.md) and tests a real Nix Oniguruma library with a separately linked client. In Bookworm it runs a bundled client whose original directory lacks the SONAME link. It then verifies a missing dependency, installs both library/client pairs, checks the loader cache, upgrades `libuphello1` under the unchanged executable, runs both clients and checks removal.

## Release evidence

Use the [release checklist](plans/v0.1.0.md). Hold the source tree, inputs, index contents, metadata, tool versions and `SOURCE_DATE_EPOCH` constant. Compare artifacts with `cmp`. Each workflow comparison uses the same input mode. Directory packages also carry data files and naturally differ from single-file packages.

The v0.1.0 verification on x86_64 used pinned GNU Hello 2.12.3 with a GLIBC_2.34 requirement and Bookworm libc6 2.36. Both package forms installed and ran successfully. The arm64 archive was also cross-checked using the corresponding pinned AArch64 output and real arm64 indexes. The loader was `/lib/ld-linux-aarch64.so.1` and the RUNPATH was `/usr/lib/aarch64-linux-gnu:/usr/lib`. Run the integration app on an AArch64 host before claiming native execution there.

## Debian system lab

The [Debian 13 generation experiment](debian-system.md) has independent inputs and checks. It needs x86_64 Linux. Only its fast importer and policy tests run in the default flake checks. The first command below runs them directly. The following targets include a Debian source rebuild, an isolated dpkg lifecycle comparison and three boots with a shared state disk.

```sh
nix develop .#debian-system -c python3 -B -m unittest discover -s debian
nix build .#debian-system -o result-debian-system
nix run .#debian-rollback
nix build .#debian-rollback-check --no-link -L
```

The [expected evidence and limitations](debian-system.md#what-the-tests-establish) are independent of the v0.1.0 CLI release.

## Additional experiments

The [Nix → Homebrew tests](homebrew.md#reproduce-the-checks) check universal Mach-O executables and private libraries. `nix flake check` covers gojq, a synthetic two-library graph and expected failures. `nix build --no-link .#homebrew-zstd-check` exercises the actual Zstandard Darwin outputs. On x86_64 Linux, `nix run .#homebrew-test` lets Homebrew fetch and unpack both casks in a disposable Podman container, then checks that a damaged archive and a Linux installation fail for each. The initial image pull is about 2 GB. This test leaves the host's Homebrew state alone.

The [retargeting lab](retargeting-lab.md) is optional and uses external sample artifacts. It checks the extra `ld-linux-aarch64.so.1` dependency in the pinned arm64 build, converts [Homebrew Linux bottles](retargeting-lab.md#convert-homebrew-linux-bottles) and compares the Mach-O linkage of Nix and Homebrew builds. The Mac experiments inspect files on Linux. [Native Mac acceptance](retargeting.md#what-a-mac-must-verify) remains pending. Use the [installed-cask test](../tests/verify-macos.sh) on a Mac.

The [QEMU experiment](retargeting-lab.md#optional-arm64-execution-under-qemu) runs the extracted arm64 Linux executables from both sources in a Bookworm arm64 container on x86_64. Both loaded Debian's libc and passed the greeting and version checks under emulation. It does not run an arm64 `dpkg` installation or boot a macOS VM.

The [locale control](retargeting-lab.md#optional-locale-control) exercises translated greetings directly from the installed catalogs.
