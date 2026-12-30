# Working on unpatchelf

This Nushell CLI converts Nix outputs into Debian packages. Start with
[`src/unpatchelf.nu`](src/unpatchelf.nu), [architecture](docs/architecture.md)
and the [v1 manifest contract](docs/manifest.md). The
[original design](docs/superpowers/specs/2026-03-27-unpatchelf-design.md)
documents the early prototype.

## Development

Use Nix flakes for project development. Keep required tools and dependencies in
the project flake, keep `flake.nix` and `flake.lock` under version control, run
environment-dependent commands with `nix develop -c`, and expose reproducible
builds and checks through the flake. Make new source and fixture files visible
to the Git flake before testing them.

Run from the repository root.

```sh
nix develop -c nu src/unpatchelf.nu --help
nix develop -c nu tests/test_resolve.nu
nix develop -c bash -eu -c 'for test_file in tests/test_*.nu; do nu "$test_file"; done'
nix flake check
nix build --no-link
nix run . -- --help
```

Use `$env.HELLO`, `$env.TEST_MIRROR` and `$env.UNPATCHELF` from the shell
for tests. Keep offline checks independent of registries and a running Nix
daemon. Run `nix build .#debian-demo --no-link` for reproducible Debian examples
and `nix run .#debian` for installation, translations and library upgrades in
isolated Bookworm containers. Use [testing.md](docs/testing.md) for opt-in verification.

The [Debian system lab](docs/debian-system.md) is separate from the Bookworm
converter. Use `nix develop .#debian-system -c` for its tools on x86_64 Linux.
Run `nix build .#debian-system --no-link` and `nix run .#debian-rollback`
after changes to the lab. Keep the source-builder and dpkg lifecycle tasks
inside their networkless guests. Keep host keys off the store and out of logs.
The small archive import and policy tests also run in `nix flake check`.

The [experimental Homebrew builder](docs/homebrew.md) uses `nix develop .#homebrew -c`.
Keep Darwin cache inputs out of the default checks. For changes to the Mac
builder, run `nix build --no-link .#homebrew-zstd-check` and, on x86_64 Linux
with Podman, `nix run .#homebrew-test`. Record Mac execution separately.

## Conventions

- Use file-relative `use` imports, structured records and argument-based
  external commands. Check exit codes explicitly when using `complete`.
- Keep stdout suitable for JSON. Send progress, warnings and errors to stderr.
- Use unique temporary directories and clean them up on success and failure.
  Keep source files untouched. Stage copies before changing permissions or ELF headers.
- Add a regression test with each fix. Update the manifest reference and CLI
  examples with any contract changes.

## Review guidelines

- Follow the same input through `analyze`, `resolve` and `build`. Compare the
  staged commands with `package`. Test a single ELF inside a store output and
  the entire directory. Build a saved manifest from another working directory.
- Keep analysis target-independent. Check `src/elf.nu` and `src/nix-closure.nu`
  against real files and parser fixtures. Test a wrapper with a store reference,
  the default failure and the warning from `--ignore-nix-refs`.
- Check `src/contents.nu` and `src/resolve.nu` with compressed indexes. Verify
  provider selection, numeric glibc comparisons across binaries and `Depends`.
- Inspect `src/build.nu` output with `ar`, `tar` and `dpkg-deb`. Check metadata,
  paths, permissions, symlinks, interpreter and RPATH. Use `src/arch.nu` for
  both x86_64 and aarch64 mappings.
- Smoke-test the packaged CLI outside the development shell. Report the failing
  input, observed impact, and relevant file and line for each finding.
