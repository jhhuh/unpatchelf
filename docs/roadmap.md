# Roadmap

The current deliverable is a Debian executable package converter with an opt-in [runtime library preview](debian-libraries.md). The [v1 manifest](manifest.md) is an intermediate description tied to the source filesystem. A portable archive will need a way to carry those bytes and express more of the runtime contract.

| Milestone | Objective | Question to settle |
| --- | --- | --- |
| v0.1 | Debian executable packages | Can a pinned Nix output run on clean Bookworm after conversion? See [verification](testing.md) |
| v0.2 | Debian library packages | SONAME links, symbols, shlibs and an upgrade test work for one library. How should multiple providers, versioned imports and development packages work? |
| v0.3 | Nix build hooks | Can builds avoid wrappers, absolute data paths and embedded store references before conversion? |
| v0.4 | Backend interface and RPM | Which facts remain common across package managers, and which belong to individual resolvers and builders? |
| v0.5 | Retargetable archive specification and reference implementation | How should an archive bind immutable payloads to target-independent requirements and support late resolution? |

The [Debian system lab](debian-system.md) now imports real Debian packages into a Nix store and exercises a source rebuild and rollback. Its next steps include more service families, state migrations and lifecycle coverage. Research beyond these milestones includes musl and Alpine compatibility and installation-time resolution. ABI changes may require rebuilding. The [original design](superpowers/specs/2026-03-27-unpatchelf-design.md) records the longer-term motivation.

The [translation regression test](retargeting.md#a-working-binary-with-a-broken-feature) now passes for a narrow set of gettext paths. A build hook should make those programs relocatable directly and describe other resource locations. The [experimental Homebrew builder](homebrew.md) produces local casks from cross-compiled gojq and existing Zstandard Mach-O outputs with a private dylib. The [native Mac checks](homebrew.md#try-it-on-a-mac) are pending. The [broader proposal](retargeting.md#designing-a-homebrew-backend) covers provider substitution, more complex search paths and distribution signing. General macOS conversion has no assigned release.
