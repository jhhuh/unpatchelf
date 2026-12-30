# Architecture

The command dispatcher in [unpatchelf.nu](../src/unpatchelf.nu) calls the same functions for the three staged commands and `package`. Only the staged workflow serializes intermediate JSON. The boundary between analysis and resolution allows future resolvers to reuse the build facts.

[From Nix builds to native packages](retargeting.md) traces these steps through a real executable, compares Nix and Homebrew builds and proposes how to separate binary inspection from the choice of package manager.

The [Debian system lab](debian-system.md) starts from Debian archives and a pinned source recipe. Its own [generation plan](../debian/compose.py) binds conventional paths and service units to store objects. The lab has a separate dependency lock and does not change the converter's v1 schema.

The [macOS experiments](homebrew.md) share the [`lib.mkHomebrewCask` flake function](../nix/mk-homebrew-cask.nix). The [Nushell relocator](../nix/relocate-macho.nu) inspects each thin Mach-O independently, plans the private library layout, edits staged copies and checks the signed universal outputs. The [examples](../nix/homebrew.nix) supply a cross-compiled Go program and existing Darwin builds of Zstandard. The relocation report is separate from the v1 Debian manifest.

## Analysis

[analyze.nu](../src/analyze.nu) expands the input, checks its filesystem type and records both an absolute source and a relative payload name. A file inside a Nix output stays in single-file mode. Directories carry package metadata, a closure and non-ELF reference findings. A local copy of an output has an empty closure.

[elf.nu](../src/elf.nu) checks the four ELF magic bytes. It runs the locked GNU `readelf` in the C locale with wide headers, program segments, dynamic entries and version information. It rejects unreadable or unsupported ELF files and keeps null fields for absent optional features. Numeric GLIBC requirements come from the version needs section. Other tags are recorded for inspection. [arch.nu](../src/arch.nu) maps supported machines to Debian architectures, loaders and multiarch tuples. A directory must have one architecture.

[nix-closure.nu](../src/nix-closure.nu) asks `nix-store -qR` for the runtime closure of a store output. It reads dependency SONAMEs, falling back to shared object filenames when needed. The top-level scan includes hidden files, ignores symlinks while reading files, and searches non-ELF bytes for store references. No input executable is run during conversion.

## Resolution

[manifest.nu](../src/manifest.nu) checks the [v1 contract](manifest.md) at the stage boundaries. [resolve.nu](../src/resolve.nu) checks non-ELF store references before network access for ordinary packages. Library mode selects one ELF first and omits the other files. It collects distinct external DT_NEEDED names, accounting for libraries provided directly in the output's `lib/` directory.

[contents.nu](../src/contents.nu) downloads both gzip indexes to a private directory on the cache filesystem. After both pass gzip validation it publishes the directory by rename, or exchanges it with an existing generation using GNU `mv --exchange`. A failed download leaves the last good pair in place. Refresh requires a filesystem supporting atomic directory exchange. [Cache details](cli.md#mirrors-and-cache) include the lookup key and lifetime.

The reader streams decompressed text through awk. Only rows matching required basenames and the candidate package stanzas plus libc6 enter Nushell. The parser strips section prefixes and expands comma-separated providers. Candidates must appear in Packages. Search order is `usr/lib/<tuple>`, `lib/<tuple>`, `usr/lib`, then `lib`. Package name breaks ties lexicographically. A private plugin directory or another ABI's library is insufficient.

[versions.nu](../src/versions.nu) compares integer components, padding missing components with zero. The maximum requirement across all binaries must fit the target libc6 version. This same maximum sets the minimum libc6 dependency. Other dependencies are sorted and deduplicated. The closure mapping covers only selected providers.

## Payload layout

[build.nu](../src/build.nu) derives destinations from one layout table. A single file goes into `usr/bin/`. Directory inputs use the following mappings, retaining subdirectories.

| Source | Package path |
| --- | --- |
| `bin/`, `sbin/`, `libexec/` | `usr/bin/`, `usr/sbin/`, `usr/libexec/` |
| `lib/` | `usr/lib/<tuple>/` |
| `share/`, `include/` | `usr/share/`, `usr/include/` |
| `etc/` | `etc/` |

Unmapped top-level data is omitted. An ELF at an unmapped location fails the build. Internal relative links are preserved or adjusted for relocation. Absolute, dangling and escaping links fail. When a required SONAME comes from a bundled shared object directly under `lib/`, the builder creates a missing relative SONAME link in staging. Two providers for that name or a conflicting destination fail the conversion.

Staging copies retain executable bits and strip setuid and setgid. The builder patches each listed ELF, sets an interpreter only where PT_INTERP existed, and replaces dynamic search paths with the ordered paths in the resolution. Static executables without dynamic requirements need no changes.

The builder writes `DEBIAN/control`, normalizes timestamps to `SOURCE_DATE_EPOCH` (default 1), and runs `dpkg-deb --root-owner-group -Zgzip --build` with metadata checks enabled. The completed archive is moved to its destination. The private staging directory is removed on success or command failure.

## Gettext catalogs

After patching a directory payload, [locale.nu](../src/locale.nu) looks for installed nonempty gettext catalogs, an import of `bindtextdomain` and the exact source output's `share/locale` C string inside allocated read-only `.rodata`. It replaces the start of that string with `/usr/share/locale` and a NUL. It keeps the file length and other offsets fixed. A final ELF scan warns about surviving Nix paths. See the [experiment and its limits](retargeting.md#a-working-binary-with-a-broken-feature).

## Runtime libraries

[library.nu](../src/library.nu) validates one versioned SONAME and chooses the library's real file. The [library workflow](debian-libraries.md) stages just that file and the relative link the loader needs. The public library uses the multiarch search directory and has no RPATH, RUNPATH or interpreter. Its control archive adds `shlibs`, `symbols` and an `ldconfig` trigger. A previous package can supply the symbols baseline.

A local provider takes precedence over the index for its exact SONAME. The resolver validates the package and its real ELF before accepting a versioned dependency. During build the client needs only the resolved plan and its own input files.

## Scope

This pipeline assumes trusted manifests and immutable inputs. It copies directory data from disk at build time. It does not vendor the closure, rewrite scripts or arbitrary embedded data, validate the converter's mirror against signed Release metadata, or generate maintainer scripts. See the [roadmap](roadmap.md) and the [historical design](superpowers/specs/2026-03-27-unpatchelf-design.md).
