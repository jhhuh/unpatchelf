# Changelog

## Debian system experiment · Unreleased

- [Boot two Debian 13 generations](docs/debian-system.md) from a locked package set in QEMU. Check a source rebuild of OpenSSH, socket activation, authenticated SSH sessions, state preservation and rollback. Compare generated PAM files and installation effects with a separate disposable Debian guest.

## Debian runtime library preview · Unreleased

- Package a single versioned shared library and its SONAME link in a multiarch directory. Generate `shlibs`, `symbols` and the `ldconfig` trigger.
- Use one trusted local library archive for dependency resolution. Compare upgrades with an earlier symbols file and reject removed exports.
- Build the [reproducible demo](docs/debian-libraries.md) and verify installation, upgrade and removal in a disposable Bookworm container.

## 0.1.0 · Unreleased

First prepared release for Nix executable conversion to Debian Bookworm.

- Package the full Nushell CLI, dependencies, pinned Hello and offline checks in a Nix flake.
- Analyze single files and output directories, including ELF files without an interpreter. Report malformed files, mixed architectures and non-ELF store references.
- Resolve SONAMEs from filtered gzip indexes and compare glibc requirements numerically. Isolate mirror caches by suite and architecture.
- Stage Debian paths, preserve executable permissions and relative links, patch runtime paths and create repeatable archives with dpkg-deb.
- Verify both workflows on clean Bookworm amd64. Run the extracted arm64 Hello executable in Bookworm under QEMU. Native ARM execution remains unverified.
- Relocate Hello's gettext directory when the full output supplies catalogs. Test French, German and Korean on Bookworm. [Warn about surviving store references](docs/retargeting.md#a-working-binary-with-a-broken-feature) in staged ELF files.

**Migration** — Regenerate unversioned manifests with `analyze` and `resolve`. Provide `--name` and `--version` when packaging a single file. Progress goes to stderr. See the [CLI reference](docs/cli.md) and [support matrix](README.md#support-and-limits).
