# unpatchelf

Convert a Nix-built Linux executable or output directory to a Debian package without recompiling it. The converter reads ELF headers, resolves shared libraries against Debian indexes, and rewrites the dynamic loader and search path in a staging directory.

**v0.1.0 release preparation** · Debian 12 (Bookworm) is the reference target. Both the single executable and the complete output of GNU Hello 2.12.3 have been installed and run on amd64 without a Nix store.

**Debian runtime libraries** · `nix build .#debian-demo -o result-debian` produces Hello, a library, a separately packaged client and a library upgrade. The [library preview](docs/debian-libraries.md) exercises dependency checks and an upgrade with an unchanged client.

**Debian on Nix** · The [system lab](docs/debian-system.md) builds two bootable Debian 13 generations with Debian systemd and a real Nix store. On x86_64 Linux, `nix run .#debian-rollback` boots the published OpenSSH package, switches to a Debian source rebuild, then rolls back. The guests have no external network. The first build includes a source build in QEMU.

**Nix → Homebrew on macOS** · The [experimental cask builder](docs/homebrew.md) packages both Apple silicon and Intel code. Run `nix build .#homebrew-zstd -o result-homebrew-zstd` to relocate two existing Nix Darwin builds of Zstandard and their private library, or `nix build .#homebrew -o result-homebrew` to cross-compile gojq from source. Both bundles were built and unpacked by Homebrew on Linux. Mac installation and execution remain unverified.

Read [From Nix builds to native packages](docs/retargeting.md) for the motivation, a walkthrough of the converter and a design for handling other Mac applications. The [companion lab](docs/retargeting-lab.md) explores the reverse direction with Homebrew Linux builds of Hello and inspects real Mac executables on Linux.

## Install and try it

From this checkout on Linux, use Nix with flakes enabled. `nix build` makes the CLI available at `./result/bin/unpatchelf`. Add that directory to your PATH for the current shell. The flake supplies Nushell and the runtime tools.

```sh
nix build
export PATH="$PWD/result/bin:$PATH"
hello=$(nix build .#hello --no-link --print-out-paths)
unpatchelf package "$hello" --target bookworm -o hello.deb
nix develop -c dpkg-deb --info hello.deb
```

Expect a package named `hello` with `Depends: libc6 (>= 2.34)`. The first resolution downloads two compressed indexes from `https://deb.debian.org/debian`. For a self-contained demonstration after fetching the flake dependencies, see the [fixture mirror](docs/testing.md#offline-checks).

To inspect each step, keep the input available and run these commands in the same shell.

```sh
unpatchelf analyze "$hello" -o manifest.json
unpatchelf resolve manifest.json --target bookworm -o resolved.json
unpatchelf build resolved.json -o staged.deb
nix develop -c cmp hello.deb staged.deb
```

For a single file, supply both package metadata flags at build time.

```sh
unpatchelf package "$hello/bin/hello" --name hello --version 2.12.3 --target bookworm -o single.deb
```

Run `nix run .#integration` for a live conversion and installation test in disposable Bookworm containers. It needs network access and a working Podman environment. See [testing](docs/testing.md) for the separate mirror and container checks.

## Support and limits

| Input or environment | v0.1.0 status |
| --- | --- |
| x86_64 Linux → Debian amd64 | Both Hello workflows, three translations, runtime libraries and a client upgrade test on Bookworm |
| AArch64 Linux → Debian arm64 | Hello and libonig5 matched the live indexes. Extracted Hello ran under [QEMU in arm64 Bookworm](docs/retargeting.md#what-we-actually-emulated). Native ARM installation and execution unverified |
| One little-endian ELF64 executable | Installed as `/usr/bin/<basename>`. Static executables with no dynamic requirements are copied unchanged |
| Output directory | Standard trees, executable helpers, bundled shared objects and internal relative links. See [layout](docs/architecture.md#payload-layout) |
| Other suites with matching Debian indexes | Configurable, unverified |
| Mixed architectures, ELF32, relocatable objects, broken or external symlinks | Rejected |
| Non-ELF store references | Block resolution by default. The override warns and leaves references intact |
| One versioned shared library | [Preview](docs/debian-libraries.md) with `--library`, `--provider` and `--previous` |
| RPM, musl, non-Linux targets in the CLI | [Future work](docs/roadmap.md) |

Use trusted inputs, manifests and mirrors. Review the result before installing it. Resolution checks numeric glibc symbol requirements and direct SONAME providers. It cannot guarantee compatibility for other symbol versions, CPU extensions, plugins, scripts or data paths compiled into the binary. Directory inputs should stay unchanged between analysis and build.

**Translations.** The full Nix output of Hello finds its installed catalogs on Bookworm. [The regression test](docs/retargeting.md#a-working-binary-with-a-broken-feature) checks French, German and Korean. A single executable omits catalogs and warns about the retained store path. Other embedded paths still need review.

## Documentation

- [Commands and troubleshooting](docs/cli.md) · [JSON manifest v1](docs/manifest.md)
- [Debian library packaging and upgrades](docs/debian-libraries.md) · [Bootable Debian generations](docs/debian-system.md)
- [What did a successful shell script establish?](docs/shell-effects.md) · A missing Debian authentication step and a shell assertion that could silently pass
- [Architecture](docs/architecture.md) · [Testing and verification](docs/testing.md)
- [Nix to Homebrew on macOS](docs/homebrew.md) · [Retargeting guide](docs/retargeting.md)
- [Maintainer instructions](AGENTS.md) · [Release checklist](docs/plans/v0.1.0.md)
- [Changelog](CHANGELOG.md) · [Retargetable archive roadmap](docs/roadmap.md)

## License

[MIT](LICENSE), copyright © 2026 unpatchelf contributors. Converted software retains its own license.
