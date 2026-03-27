# unpatchelf

Retargetable Nix package converter. Converts Nix-built packages into Debian packages without rebuilding.

## Quick start

```bash
nix develop  # enter dev shell with nu, patchelf, readelf
nu src/unpatchelf.nu --help
nu src/unpatchelf.nu analyze /nix/store/...-hello-2.12.1/bin/hello
nu src/unpatchelf.nu package /nix/store/...-hello-2.12.1 --target bookworm
```

## Architecture

Three-phase pipeline: `analyze` → `resolve` → `build`
- analyze: ELF inspection → distro-independent JSON manifest
- resolve: manifest + target release → resolved manifest with Debian deps
- build: resolved manifest → .deb package

## Testing

```bash
nix develop -c nu tests/test_elf.nu
nix develop -c nu tests/test_arch.nu
nix develop -c nu tests/test_contents.nu
nix develop -c nu tests/test_nix_closure.nu
nix develop -c nu tests/test_resolve.nu
nix develop -c nu tests/test_build.nu
nix develop -c nu tests/test_analyze.nu
nix develop -c nu tests/test_integration.nu
```

## Key files

- `src/elf.nu` — readelf output parsing
- `src/arch.nu` — architecture constants (interpreter paths, multiarch tuples)
- `src/contents.nu` — Debian Contents/Packages index parsing and caching
- `src/nix-closure.nu` — Nix store path parsing and closure walking
- `src/analyze.nu` — Phase 1: ELF analysis (Mode 1: single binary, Mode 2: derivation)
- `src/resolve.nu` — Phase 2: soname → Debian package mapping with glibc check
- `src/build.nu` — Phase 3: .deb assembly with patchelf and FHS layout
- `src/unpatchelf.nu` — CLI entry point

## Nushell notes

- Version 0.111+ (from nixpkgs-unstable)
- Module imports: `use` not `source`; resolves relative to file location
- Return types: `: nothing -> string` syntax
- External commands: `^cmd` or `run-external`
- Avoid `^tar -czf` with string-interpolated paths from test files — use `^bash -c` wrapper
- `bytes at 0..3` for 4-byte ranges (inclusive)
