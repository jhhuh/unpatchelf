# unpatchelf

> **WIP** — This project is under active development and not yet ready for production use.

Convert Nix-built packages into Debian packages without rebuilding.

Nix uses `patchelf` to point ELF binaries into the Nix store. `unpatchelf` reverses this — rewriting binaries to use standard FHS paths and resolving runtime dependencies against Debian's package index.

## Why

The long-term goal is to design a **retargetable binary archive format** where dependency resolution happens at installation time, not build time. Unlike Nix's NAR format (which bakes in store paths), this format separates "what was built" from "how it links at runtime" — enabling the same build artifact to target Debian, RPM, Alpine, or even NixOS with different resolvers.

`unpatchelf` is the discovery vehicle: a working Nix → `.deb` converter whose intermediate manifest evolves into that format specification.

## How it works

Three-phase pipeline:

```
analyze → resolve → build
```

1. **Analyze** — Inspect ELF binaries (via `readelf`) and Nix closure (via `nix-store -qR`). Produces a distro-independent JSON manifest.
2. **Resolve** — Map sonames to Debian packages using the `Contents-<arch>.gz` index. Check glibc version compatibility. Fail on unresolvable Nix store references.
3. **Build** — Copy files to FHS layout, run `patchelf` to set interpreter and rpath, assemble `.deb`.

## Quick start

```bash
# Enter dev shell
nix develop

# Analyze a single binary
nu src/unpatchelf.nu analyze /nix/store/...-hello-2.12.1/bin/hello

# Analyze a full Nix package
nu src/unpatchelf.nu analyze /nix/store/...-hello-2.12.1

# All-in-one: Nix package → .deb
nu src/unpatchelf.nu package /nix/store/...-hello-2.12.1 --target bookworm
```

## Requirements

- Nix (with flakes)
- That's it — `nix develop` provides nushell, patchelf, binutils, and everything else

## Status

- [x] ELF analysis (readelf parsing, glibc version detection)
- [x] Nix closure walking and soname mapping
- [x] Debian Contents/Packages index parsing
- [x] Dependency resolution with glibc version check
- [x] `.deb` assembly with patchelf
- [x] CLI with analyze/resolve/build/package commands
- [x] End-to-end test (nixpkgs#hello → .deb)
- [ ] Real Debian mirror integration test
- [ ] Library packaging with `dh_makeshlibs`
- [ ] Nix build hook for clean outputs
- [ ] RPM target
- [ ] musl/Alpine support
- [ ] Retargetable archive format spec

## Architecture

Written in [Nushell](https://www.nushell.sh/) — structured data pipelines for parsing readelf output, Debian indexes, and JSON manifests. External tools: `patchelf`, `readelf` (pinned via Nix flake).

## License

TBD
