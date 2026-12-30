# From Nix builds to native packages

*Why unpatchelf works on Debian, where it stops, and how to apply the same idea to Homebrew on macOS*

A team builds a command-line tool with Nix. Its production machines install Debian packages, and its developers use Homebrew on Macs. The release engineer wants to keep the tested build, give each group an ordinary installation command, and avoid maintaining two more build recipes. How much of that work can be shared?

**Share the analysis and packaging process. Build a native executable for each operating system and CPU combination.** A Linux ARM64 executable and a macOS ARM64 executable can run on similar processors, yet they ask different operating systems to load different kinds of files. Changing a path cannot turn one into the other.

**For Nix → Homebrew on a Mac, start with the [two working package builds](homebrew.md).** On Linux, `nix build .#homebrew -o result-homebrew` cross-compiles gojq from source. `nix build .#homebrew-zstd -o result-homebrew-zstd` reuses existing Darwin builds of Zstandard, relocates the matching library for each architecture and produces a universal Mac cask.

This guide follows GNU Hello and jq from actual binary headers to deployment decisions. For the opposite direction, [Booting Debian generations from the Nix store](debian-system.md) traces a Debian package and its source rebuild through an actual service switch and rollback. The [companion lab](retargeting-lab.md) reproduces the measurements, including a working Homebrew Linux → Debian conversion and two experimental Mach-O rewrites on Linux.

| Question | Answer and evidence |
| --- | --- |
| Can a Nix Linux executable run in Debian without Nix? | **Verified** for GNU Hello 2.12.3 on Bookworm amd64. Both single-file and whole-output conversions installed and ran. The full Nix output also passed French, German and Korean translation tests. |
| Can the same converter target Linux ARM64? | **Emulated execution verified.** The arm64 executables extracted from Nix-derived and Homebrew-derived Debian packages ran under QEMU in arm64 Bookworm. Native ARM execution remains unverified. |
| Can Nix produce a macOS binary that Homebrew understands? | **Built and unpacked.** The [flake examples](homebrew.md) package gojq and Zstandard with ad hoc signatures. Homebrew checked their archive digests and unpacked both on Linux. Mac policy checks and execution remain open. |
| Can today's CLI convert arbitrary Nix outputs into Mac packages? | **No.** [CLI analysis](../src/elf.nu) expects ELF and the [builder](../src/build.nu) emits Debian archives. The [Homebrew builder](homebrew.md#use-the-builder-in-another-flake) accepts selected pairs of Mach-O inputs separately. |
| Could Homebrew be the source instead? | **Verified for a Linux example.** We packaged Hello from a Homebrew Linux bottle and ran it in Debian amd64. [Using a macOS keg](#using-homebrew-as-the-source) still needs a Mach-O implementation. |

## Reading guide

1. [Why retarget an existing build?](#why-retarget-an-existing-build)
2. [What a binary asks of a machine](#what-a-binary-asks-of-a-machine), [why AArch64 matters](#why-aarch64-matters) and [what QEMU ran](#what-we-actually-emulated)
3. [Following Hello through the Debian implementation](#following-hello-through-the-debian-implementation)
4. [A working binary with a broken feature](#a-working-binary-with-a-broken-feature)
5. [What changes on macOS](#what-changes-on-macos)
6. [What Homebrew actually installs](#what-homebrew-actually-installs)
7. [Two experiments with real Mac binaries](#two-experiments-with-real-mac-binaries)
8. [Designing a Homebrew backend](#designing-a-homebrew-backend)
9. [What a Mac must verify](#what-a-mac-must-verify)
10. [Using Homebrew as the source](#using-homebrew-as-the-source)
11. [Where the idea leads](#where-the-idea-leads)

## Why retarget an existing build?

### Nix has already solved a different problem

Suppose a program depends on a particular build of a library. A Nix build can record an absolute reference to that library's store path. A second program can refer to a different build of the same library without changing the first program's environment. The paths make the chosen inputs explicit.

A Nix output and the store objects it references, recursively, form its **closure**. If the receiving machine also uses Nix, [copying the closure](https://nix.dev/manual/nix/stable/command-ref/new-cli/nix3-copy.html) preserves those choices. That is usually the right answer when the priority is running the same set of artifacts.

A Debian administrator may instead want `apt` to own the installation, supply the machine's libc, apply distribution updates and remove the program cleanly. A Mac team may want to deliver an internal tool through an existing Homebrew tap. The package manager then takes responsibility for some of the runtime environment.

That changes the engineering question. Which original choices must survive exactly, which can the destination supply, and how do we test the resulting program?

### Pick a distribution strategy deliberately

| Strategy | What it preserves | What the maintainer takes on |
| --- | --- | --- |
| Copy the Nix closure | The selected store objects and their identities | Provide a suitable store on the destination |
| Build a native package from source | The project's source and the destination's normal build conventions | Maintain a build for that ecosystem and test its result |
| Bundle private dependencies | Control over the selected library versions | Ship, update, test and account for those dependencies |
| Resolve against target libraries | The program's compiled implementation, with selected loader metadata rewritten | Demonstrate compatibility with independently updated providers and retest upgrades |

Retargeting is attractive when a team controls the builds, compilation is expensive, and several deployment environments share an ABI. A small program with a simple upstream build may be cheaper to rebuild. A plugin host with a large private runtime may be safer to ship with its original dependencies. A single release can use several strategies, even within one package.

For example, a converted jq package might keep its exact matching `libjq`, use the operating system's C runtime and rely on a package manager for its regular-expression library. Each of those decisions needs separate evidence.

## What a binary asks of a machine

A package bundles files and instructions for installing them. A **loader** brings executable code and libraries into a process. An **application binary interface**, or ABI, defines details that separately compiled pieces rely on, such as calling conventions, data layout and available symbols. A package can install successfully even when the loader will reject its executable. A program can launch successfully and still use an incompatible library or look for its data in the wrong place.

Before picking a package format, check the following layers.

| Layer | Typical evidence | What a converter can do |
| --- | --- | --- |
| CPU and instruction set | Machine type, subtype, required CPU features | Choose a compatible build or architecture slice. A different instruction set usually needs another build. |
| Operating system and executable format | ELF headers, Mach-O platform and minimum OS | Choose a matching native artifact. Converting a container format leaves system calls and platform APIs unchanged. |
| Dynamic linkage | Interpreter, library identities, symbol versions, search paths | Choose compatible providers and edit references on a copy. |
| Application behavior | Data directories, plugins, interpreters, child processes, environment | Inspect paths, supply resources, change build settings and exercise features. |
| Installation and trust | Package metadata, ownership, signatures, update policy | Produce the correct native artifact and verify it after installation. |

### Why AArch64 matters

The [initial design](superpowers/specs/2026-03-27-unpatchelf-design.md#architecture-support) named x86_64 and AArch64 together. It gives no historical rationale for that choice. The practical benefit is measurable. The second architecture exposes assumptions about the first.

| Nix system for the output | Executable | Destination label | Loader expected on the destination |
| --- | --- | --- | --- |
| `x86_64-linux` | ELF64 x86-64 | Debian `amd64` | `/lib64/ld-linux-x86-64.so.2` |
| `aarch64-linux` | ELF64 AArch64 | Debian `arm64` | `/lib/ld-linux-aarch64.so.1` |
| `aarch64-darwin` | Mach-O arm64 | Homebrew tag such as `arm64_sequoia` | `/usr/lib/dyld` in the inspected executable |
| `x86_64-darwin` | Mach-O x86_64 | Intel Mac build | `/usr/lib/dyld` in the inspected executable |

The Linux names come from [the architecture table](../src/arch.nu). The Mac rows are observations from the [lab](retargeting-lab.md#read-the-darwin-outputs), outside the current converter's supported platforms. A Homebrew bottle tag includes deployment information beyond the CPU.

In the locked Linux builds of Hello, x86_64 records just `libc.so.6` in its list of needed libraries. AArch64 records **both** `libc.so.6` and `ld-linux-aarch64.so.1`. The latter also appears in the interpreter path. Debian's arm64 index assigns both names to `libc6`. Resolving the two names should produce one package dependency. A test fixture that only substitutes `aarch64-linux-gnu` for `x86_64-linux-gnu` misses that difference.

This also separates the **machine running the converter** from the **machine that will run the payload**. An x86_64 Linux host can inspect AArch64 ELF headers, select the arm64 index and assemble an arm64 archive. That operation produces no evidence about execution on an ARM processor.

### What we actually emulated

Homebrew distributes builds for several operating systems. The word *Homebrew* alone says nothing about the executable format. We used four different tests on the same x86_64 Linux host.

| Input | Environment | What ran |
| --- | --- | --- |
| Nix `x86_64-linux` and Homebrew `x86_64_linux` | Bookworm amd64 container | `dpkg` installed the packages and Linux executed Hello directly. |
| Nix `aarch64-linux` and Homebrew `arm64_linux` | Bookworm arm64 container with `qemu-aarch64` | QEMU ran the extracted Linux executables and the container's arm64 dynamic loader and libc. |
| Nix Darwin builds and Homebrew `arm64_sequoia` | LLVM tools on Linux | Only the inspection and editing tools ran. The Mac programs remained files on disk. |
| Nix cross-build of gojq → macOS cask | Linux Go compiler, LLVM, `rcodesign` and a Homebrew container | The host compiled both Mac slices and Homebrew fetched and unpacked the finished executable. The Mac binary never ran. |
| Nix Darwin builds of Zstandard → macOS cask | Nix binary cache, Nushell, LLVM, `rcodesign` and a Homebrew container | The builder relocated the executable and its matching library for each CPU. Both files survived Homebrew extraction byte for byte. The loader still needs testing on macOS. |

[QEMU user-mode emulation](https://www.qemu.org/docs/master/user/) translates instructions for one process and handles its system calls through the host OS. The Debian container supplies the filesystem. No guest kernel booted and no macOS image was involved. The [lab](retargeting-lab.md#optional-arm64-execution-under-qemu) makes the two Linux loaders visible.

```text
x86_64 Linux kernel
  └─ Bookworm arm64 container
       └─ /emulator/ld-linux-x86-64.so.2      starts the host emulator
            └─ qemu-aarch64 /usr/bin/hello    executes the arm64 program
                 └─ /lib/ld-linux-aarch64.so.1
                      └─ /usr/lib/aarch64-linux-gnu/libc.so.6
```

The loader listing showed the Debian arm64 libc in both cases. Both programs printed `Hello, world!`, accepted `--greeting=brew` and reported version 2.12.3. We mounted the individual executables at `/usr/bin/hello`. This measured startup and behavior under emulation. It leaves package installation on ARM, physical CPU behavior, resource files and all Mac execution for separate tests.

## Following Hello through the Debian implementation

### 1. Analyze the files without running them

The [dispatcher](../src/unpatchelf.nu) accepts a single file or a directory. [Analysis](../src/analyze.nu) checks the filesystem type. That matters because `/nix/store/…-hello-2.12.3` and `/nix/store/…-hello-2.12.3/bin/hello` select different payloads even though they have the same prefix.

For each file, the [ELF reader](../src/elf.nu) checks the magic bytes and runs GNU `readelf -W -h -d -l -V` under a fixed locale. The implementation accepts little-endian ELF64 executables and dynamic objects for the supported machines. The following observations come from the pinned x86_64 build. Store hashes are shortened here and in the following examples.

| Field | Value before conversion | Meaning |
| --- | --- | --- |
| Type | `DYN`, with a program interpreter | A position-independent executable in this case. The type alone can also describe a shared object. |
| `PT_INTERP` | `/nix/store/…-glibc-2.42-51/lib/ld-linux-x86-64.so.2` | The path the kernel uses to start the dynamic loader |
| `DT_NEEDED` | `libc.so.6` | A library the loader must locate |
| `DT_RUNPATH` | `/nix/store/…-glibc-2.42-51/lib` | A directory the loader searches for this object's dependencies |
| Highest numeric GLIBC tag in the version needs section | `GLIBC_2.34` | The highest glibc symbol version requested by this file |
| `DT_SONAME` | Absent | An executable need not publish a library identity |

Copying just this executable to a normal Debian machine can yield a confusing “No such file or directory” even when `hello` is clearly present. The kernel also has to open the requested interpreter. A missing interpreter prevents the program from reaching its own entry point. After that problem is fixed, a missing library or symbol can still prevent startup. The [Linux loader manual](https://man7.org/linux/man-pages/man8/ld.so.8.html) explains the subsequent search.

For an output directory, [the closure module](../src/nix-closure.nu) also uses [`nix-store -qR`](https://nix.dev/manual/nix/stable/command-ref/nix-store/query.html) on the store output. It inventories library names from dependencies and scans non-ELF files in the top-level output for store references. A shared library may lack a SONAME, in which case a shared-object filename supplies a useful hint.

There are three distinct sets of dependencies.

- **Store references** identify other Nix objects. The closure can contain many more objects than the program imports directly.
- **Loader requests** name the libraries each ELF file asks for. The original paths and closure help explain how those requests were satisfied.
- **Package dependencies** tell Debian what it must install. Several loader requests can map to one package. Some store references, such as a shell wrapper, may have no automatic mapping.

The [version 1 manifest](manifest.md) records both the absolute `source` and the relative `path` of each ELF. The latter is `hello` in single-file mode and `bin/hello` for the complete output. Building from another working directory works because the builder still knows the absolute input path. The manifest carries no file contents. Garbage-collecting the original output or editing a local copy can invalidate a saved recipe.

### 2. Resolve the requirements against Bookworm

[Resolution](../src/resolve.nu) checks the wrapper findings before downloading indexes. A script beginning with a shebang into the Nix store will keep trying to run that interpreter after repackaging. `--ignore-nix-refs` turns the failure into a warning and leaves the file unchanged.

The [index reader](../src/contents.nu) uses two complementary pieces of data from Debian `main`.

1. `Contents-amd64.gz` associates paths with candidate packages. For example, the Bookworm entry for `lib/x86_64-linux-gnu/libc.so.6` names `libs/libc6`. The section prefix is separate from the package name.
2. `binary-amd64/Packages.gz` supplies package records and versions. It confirms that the candidate is available and gives the release's libc6 version.

The resolver streams gzip output through awk before making Nushell records. It selects requested basenames and relevant package stanzas, splits multiple providers, excludes unavailable packages and ranks directories. It prefers `usr/lib/<tuple>` and `lib/<tuple>` over the generic directories. A stray 32-bit `libc.so.6` or private copy in a plugin tree would otherwise be an easy false match. Lexical order breaks remaining ties. That makes the choice reproducible under fixed inputs. An ambiguous policy-sensitive choice still deserves review.

**The glibc used at build time is 2.42. The largest requested symbol version is 2.34. Bookworm provides 2.36.** The relevant comparison for this check is `2.34 ≤ 2.36`. Reading the build path alone would reject a working program. The [numeric comparator](../src/versions.nu) also avoids ordering `2.9` above `2.35` as text. The highest requirement across the package sets its lower bound.

```text
Nix dependency             Loader name    Debian provider    Declared dependency
glibc-2.42-51         →    libc.so.6   →  libc6         →    libc6 (>= 2.34)
```

This is a screening test. The converter records other symbol tags but does not validate C++ ABI requirements, private glibc interfaces or every imported function. Debian's own [`dpkg-shlibdeps`](https://manpages.debian.org/bookworm/dpkg-dev/dpkg-shlibdeps.1.en.html) can use per-library `symbols` and `shlibs` information. Checking actual target libraries and comparing the results against that tooling is a useful next step.

### 3. Build and inspect the package

The [builder](../src/build.nu) copies supported trees into a private directory. A single file goes to `usr/bin/`. A complete output can add `usr/share/`, `etc/`, bundled libraries and other [mapped directories](architecture.md#payload-layout). An internal link from `bin/tool` to `../lib/tool` may need a new relative target because Debian places the library tree under a multiarch tuple.

The builder edits each staged ELF according to the recorded facts. It changes an interpreter only where one existed. The search path is updated for dynamically linked files. A static executable without dynamic requirements passes through unchanged. The [`patchelf`](https://github.com/NixOS/patchelf) operation on one executable cannot generally repair the whole tree. In particular, a parent's `DT_RUNPATH` does not automatically govern the grandchildren of that object.

For Hello, inspection of the extracted package shows the following result.

```text
Package        hello 2.12.3
Architecture   amd64
Depends        libc6 (>= 2.34)
Executable     /usr/bin/hello
Interpreter    /lib64/ld-linux-x86-64.so.2
RUNPATH        /usr/lib/x86_64-linux-gnu:/usr/lib
```

`dpkg-deb` validates the control data and builds a gzip-compressed archive with normalized ownership and timestamps. The [packaged CLI test](../tests/test_integration.nu) compares staged, direct and repeated archives byte for byte. The [live integration app](testing.md#live-and-debian-tests) installs each input form in a fresh Bookworm container with no Nix store and networking disabled. It checks the C-locale greeting, the version and the translated greetings described below.

The [runtime library preview](debian-libraries.md) tests a different boundary. It converts the implementation of `libuphello.so.1` into one package and its caller into another. Debian enforces the client's versioned dependency. The test upgrades just the provider and checks that the greeting changes while the caller's bytes stay identical. [The library module](../src/library.nu) also compares exported symbols to the previous package and rejects an upgrade that drops `uphello_revision`.

The two tests answer different questions. Identical bytes demonstrate repeatability under controlled inputs. Execution demonstrates that one tested path through the program works in that environment. Neither test covers every feature.

## A working binary with a broken feature

Hello makes a useful test because it has a feature beyond printing English text. It ships translations. The full conversion installs the French message catalog at `/usr/share/locale/fr/LC_MESSAGES/hello.mo`. In the first experiment, inspecting the edited executable with `strings` still revealed this path.

```text
/nix/store/…-hello-2.12.3/share/locale
```

Is this string used, or is it an inert record of how the software was built? We can change one thing and observe the result.

The original experiment explicitly included locale files during installation because the slim Debian image normally filters them out. It checked that the French catalog existed. It then ran the same binary with `LC_ALL=C.UTF-8` and `LANGUAGE=fr` twice in the same container.

| Files visible to Hello | Observed greeting |
| --- | --- |
| The catalog is installed under `/usr/share/locale`. There is no Nix store. | `Hello, world!` |
| A temporary link also exposes that exact directory at the original Nix path. | `Bonjour, le monde !` |

The executable, library versions, environment and catalog contents stayed the same. **The converted program could start, but it still depended on the build prefix for this feature.** The diagnostic link explains the behavior. Shipping a fake Nix store path in the package would defeat the purpose.

### How the Debian package now finds translations

The [catalog relocation step](../src/locale.nu) works on the staged ELF after `patchelf`, when file offsets are stable. It limits the edit to a specific case.

1. The source must be a whole Nix store output. The package must contain a nonempty `usr/share/locale/*/LC_MESSAGES/*.mo` file.
2. The ELF must import `bindtextdomain`. Its read-only, allocated `.rodata` section must contain the exact output path followed by `/share/locale` as a complete NUL-terminated string. A longer path or a path embedded in a sentence does not qualify.
3. At the matching file offset the builder writes `/usr/share/locale` followed by a NUL. The new string is shorter. Bytes beyond the new terminator stay untouched, preserving both offsets and potential references to suffixes. The original store file stays unchanged.

The [locale test](retargeting-lab.md#optional-locale-control) now runs without any diagnostic links. In a fresh Bookworm container, `LANGUAGE=fr` gives `Bonjour, le monde !`, `de` gives `Hallo, Welt!` and `ko` gives `안녕하세요, 여러분!`. Under QEMU, the arm64 build printed the same translations using Debian's arm64 loader. A [compiled negative fixture](../tests/test_locale.nu) checks writable strings, similar paths and a program without the gettext import.

This is a bounded heuristic. It cannot prove which code reads every reference to a string or which domain a program actually uses. It does not cover local copies, Homebrew prefixes or other resource locations. An upstream option to set target data paths or find resources relative to the program is preferable when available.

The [store-reference scanner](../src/nix-closure.nu) now checks staged ELF bytes as well. Surviving store paths trigger a warning with the affected file. The single-file Hello package demonstrates this case. It has no catalogs and falls back to English. Non-ELF references in a regular output still block resolution by default.

This example also explains why a blanket ban on the bytes `/nix/store/` would be too crude. The jq experiment below finds another surviving string with a very different purpose.

## What changes on macOS

The input to the Mac packaging step is a **Darwin build**. A Linux build machine can [cross-compile, obtain cached Mac outputs or delegate a build](homebrew.md#choose-the-build-machine-and-the-target-independently). If all we have is `aarch64-linux` Hello, obtain or build `aarch64-darwin` Hello before proceeding. Even with the same CPU, the Linux output is an ELF image that requests Linux runtime services. The Darwin output is a Mach-O image using Apple platform APIs and `dyld`.

A [universal Mac binary](https://developer.apple.com/documentation/apple-silicon/building-a-universal-macos-binary) can contain multiple compiled slices, for example arm64 and x86_64. Each slice has its own machine instructions, load commands and compatibility requirements. A Mac analyzer must inspect every supported slice and every library it reaches. Combining two already built slices is different from generating the missing one.

### Read the right fields

Apple's [library primer](https://developer.apple.com/forums/thread/715385) and [guide to dynamic library identification](https://developer.apple.com/forums/thread/736719) describe the model. These are useful correspondences, with important differences.

| Question | Linux ELF | macOS Mach-O |
| --- | --- | --- |
| Who starts dynamic linking? | `PT_INTERP` often names a loader in the Nix store | The executables inspected here request `/usr/lib/dyld` via `LC_LOAD_DYLINKER`. Leave it alone. |
| What does the consumer load? | `DT_NEEDED` often contains a bare library name | `LC_LOAD_DYLIB` records an *install name*. This may be an absolute path or a path with a dyld prefix. |
| What identity does a library advertise? | `DT_SONAME` when present | `LC_ID_DYLIB`, which is separate from any client's already recorded reference |
| Where does the loader search? | `DT_RPATH` or `DT_RUNPATH`, with different lookup rules | `LC_RPATH` contributes paths for `@rpath` references along the loading chain |
| Which versions matter? | Required symbol versions, including GLIBC tags | Platform and minimum OS per slice, dylib version fields, required symbols and any availability conditions |
| What else can prevent loading? | Missing objects, wrong ABI, incompatible CPU features | Those same classes of problem plus signing, library validation and distribution policy |

The distinction between a **library's ID** and a **consumer's request** is central. If a library changes its ID today, programs linked yesterday still carry the old string. A converter has to inventory every consumer, including other libraries. Conversely, if an executable points directly at an absolute store path, adding a search directory alone leaves that request absolute.

### Resolve paths in the context of each image

The [dyld manual](https://raw.githubusercontent.com/apple-oss-distributions/dyld/main/doc/man/man1/dyld.1) defines three useful path prefixes.

- `@executable_path` refers to the directory containing the process's main executable.
- `@loader_path` refers to the directory containing the image with this particular load command. For a plugin or library this can be a different directory.
- `@rpath` asks dyld to try the active run paths built along the dependency chain.

Consider an executable at `bin/report` and two private libraries at `lib/libreport.dylib` and `lib/libformat.dylib`. Give the executable a run path of `@loader_path/../lib` and have it request `@rpath/libreport.dylib`. The first library can declare a run path of `@loader_path` and request `@rpath/libformat.dylib`. The layout can move as a unit. Each search path is meaningful only relative to its own image.

A real implementation should also preserve the distinction between required, weak and re-exported dependencies. A missing weak dependency may be intentional. A re-export can make another library's symbols available to the consumer. Flattening those into one list loses information needed to evaluate either case. Apple's [Mach-O loader definitions](https://raw.githubusercontent.com/apple-oss-distributions/xnu/main/EXTERNAL_HEADERS/mach-o/loader.h) describe these commands and the platform version records.

System libraries need special treatment. Many live in the [dyld shared cache](https://developer.apple.com/forums/thread/715385) and can be available even if a filesystem check at the recorded path fails. Use the target platform's public library and framework interfaces, deployment availability and native tests. A missing loose file under `/usr/lib` is insufficient reason to fetch or bundle a replacement.

## What Homebrew actually installs

Homebrew has its own relocation machinery. A converter should use it where appropriate and decide which party owns the final edit to each binary.

### The installation model

A **formula** describes how to build and install software. A **keg** is an installed version of a formula in the **Cellar**. The formula's **opt prefix** is a symlink to its active keg. A **bottle** is the packaged result of a formula installation. A **tap** is a source of formulae and casks. A **cask** can install upstream prebuilt software, including a command-line tool through a `binary` artifact. See the [Formula Cookbook](https://docs.brew.sh/Formula-Cookbook#homebrew-terminology) and [Cask Cookbook](https://docs.brew.sh/Cask-Cookbook).

The following paths illustrate a default Apple silicon installation. Query the target using `brew --prefix`, `brew --cellar` and `brew --prefix oniguruma`. [Homebrew installation settings](https://docs.brew.sh/Installation) can vary across machines.

```text
/opt/homebrew/
├── Cellar/
│   ├── jq/1.8.2/
│   │   ├── bin/jq
│   │   └── lib/libjq.1.dylib
│   └── oniguruma/6.9.10/lib/libonig.5.dylib
└── opt/
    ├── jq         → active jq keg
    └── oniguruma  → active oniguruma keg
```

The versioned directory names one installation. The opt path can follow an upgrade. This is convenient, and it creates an ongoing compatibility obligation. A consumer that worked on Monday can encounter a different library through the same opt path after Tuesday's upgrade.

### Choose a delivery channel before rewriting paths

| Goal | Suitable route | Implication for the converter |
| --- | --- | --- |
| Deliver an upstream-owned, signed, self-contained CLI to Mac users | Publish a versioned archive and a `binary` cask in a team tap | Prepare its final relative layout and sign it before distribution. Keep the installed bytes intact. |
| Integrate with Homebrew-managed libraries and upgrades | Maintain a formula in a team tap with declared dependencies and tests. Build and bottle through Homebrew. | Produce a reviewed build or staging recipe, validate the installed keg and let Homebrew manage its bottle conventions. |
| Contribute a native CLI to `homebrew/core` | Follow the [core acceptance requirements](https://docs.brew.sh/Acceptable-Formulae#source-availability-and-licences) and build it from source | Use the analysis to identify dependencies and tests. A repackaged native binary alone does not meet that source requirement. |
| Deliver a Mac application or installer independent of Homebrew | Prepare a signed app or installer through the appropriate Apple distribution process | Reuse the Mach-O inspection and layout work. Bundle structure, entitlements, signing and installer behavior add separate requirements. |

The [working casks](homebrew.md) take the first route with a local tap. The gojq program uses system libraries. Zstandard adds a private copy of libzstd. Every Mach-O file extracted by Homebrew was byte-identical to the relocated Nix output. A formula is a better starting point if users specifically need Homebrew to own and update the dependency graph and we can rebuild from source.

Homebrew documents the [bottle creation and selection process](https://docs.brew.sh/Bottles). A bottle carries keg layout and formula metadata. Its selection depends on factors including the platform, available checksum and Cellar compatibility. Homebrew's [relocation implementation](https://github.com/Homebrew/brew/blob/HEAD/Library/Homebrew/keg_relocate.rb) and [macOS-specific code](https://github.com/Homebrew/brew/blob/HEAD/Library/Homebrew/extend/os/mac/keg_relocate.rb) handle placeholders and dynamic linkage. A tarball containing an executable does not acquire those semantics by changing its filename.

## Two experiments with real Mac binaries

These measurements used the project's [locked nixpkgs](../flake.lock), LLVM 21.1.8 on x86_64 Linux, and checksum-verified Homebrew `arm64_sequoia` bottles. The [lab](retargeting-lab.md#compare-actual-bottles) includes exact versions, checksums and commands. We did not execute a Mach-O file on Linux.

### Hello has one non-system library path

Both the Intel and Apple silicon Nix builds of Hello 2.12.3 request `/usr/lib/dyld`, `/usr/lib/libSystem.B.dylib` and a copy of `libiconv.2.dylib` inside the Nix store. The corresponding [Homebrew Hello bottle](https://github.com/Homebrew/homebrew-core/blob/fe81358b6d9b5d948df17cbeb60780ffd06586ce/Formula/h/hello.rb) for Apple silicon shows a candidate alternative.

| Observed field | Nix `aarch64-darwin` | Homebrew `arm64_sequoia` |
| --- | --- | --- |
| GNU Hello version | 2.12.3 | 2.12.3 |
| Minimum macOS | 14.0 | 15.0 |
| SDK used to build | 14.4 | 15.4 |
| iconv install name | `/nix/store/…-libiconv-109.100.2/lib/libiconv.2.dylib` | `/usr/lib/libiconv.2.dylib` |
| Recorded iconv compatibility and current versions | 7.0.0 and 7.0.0 | 7.0.0 and 7.0.0 |

The first experiment copied the Nix arm64 executable and used [`llvm-install-name-tool -change`](https://llvm.org/docs/CommandGuide/llvm-install-name-tool.html) to substitute the system iconv path. Reinspection showed exactly two library imports, both under `/usr/lib`, with the original minimum OS still at 14.0.

This is a **candidate mapping**. The Homebrew bottle is evidence that a related build uses the system library. It cannot establish the behavior of the edited Nix build on every intended macOS version. Check the required API, target availability, signature and actual behavior on a Mac. Do not change the minimum OS field merely to make a package appear compatible.

### jq has several consumers and a real ABI choice

Pinned Nix jq 1.8.1 splits its executable and library into different store outputs. Its Mach-O imports include these three non-system edges.

```text
bin/jq  ──────────────────────► libjq.1.dylib
   │                                  │
   │                                  │
   └────────► libonig.5.dylib ◄───────┘
```

Each arrow names a separate load command. Changing the reference from `bin/jq` to `libonig` still leaves a second reference inside `libjq`. A file-by-file replacement policy that only visits executables misses it.

The [Homebrew jq bottle](https://github.com/Homebrew/homebrew-core/blob/5d4b73f07dffdc45aced02b686a65043d1f1621e/Formula/j/jq.rb) we inspected is **1.8.2**. It illustrates Homebrew's layout. Whether its `libjq` can replace the one from 1.8.1 is a separate compatibility question. Before Homebrew installs the bottle, the executable records the following two non-system names.

```text
@@HOMEBREW_CELLAR@@/jq/1.8.2/lib/libjq.1.dylib
@@HOMEBREW_PREFIX@@/opt/oniguruma/lib/libonig.5.dylib
```

Its own `libjq` advertises `@@HOMEBREW_PREFIX@@/opt/jq/lib/libjq.1.dylib` as its ID. Even within one bottle the consumer's path and the provider's ID can be spelled differently. Those placeholders belong to Homebrew's installation process. They have no special meaning to dyld.

### Same version, different exports

The two Oniguruma builds make a controlled comparison. Their upstream versions, library filenames and Mach-O version fields match. The compiled interfaces differ.

| Observed property | Nix Oniguruma | Homebrew Oniguruma |
| --- | --- | --- |
| Upstream version | 6.9.10 | 6.9.10 |
| Library filename | `libonig.5.dylib` | `libonig.5.dylib` |
| Compatibility and current versions | 11.0.0 and 11.0.0 | 11.0.0 and 11.0.0 |
| Minimum macOS | 14.0 | 15.0 |
| Distinct names measured in the export trie | 327 | 319 |
| Names requested by Nix jq and its matching libjq that were present | 10 of 10 | 10 of 10 |

The [Nix derivation](https://github.com/NixOS/nixpkgs/blob/fdc7b8f7b30fdbedec91b71ed82f36e1637483ed/pkgs/by-name/on/oniguruma/package.nix#L24) explicitly enables the POSIX API. The [Homebrew recipe](https://github.com/Homebrew/homebrew-core/blob/fe81358b6d9b5d948df17cbeb60780ffd06586ce/Formula/o/oniguruma.rb) does not request that option. The eight extra exports from the Nix library are all `_onig_posix_` names, including `_onig_posix_regcomp`.

A client that directly requires that symbol would fail our candidate check. The measured jq client passes this particular test because it needs a different subset. Yet substituting the observed Homebrew library would raise the proposed deployment floor to at least macOS 15. A product promising macOS 14 should reject that candidate. Matching all ten names also leaves data layouts, semantics and runtime-loaded features untested.

This is the most useful rule from the experiment. **Check what this consumer requires from this provider on this target.** Comparing version strings can help shortlist candidates. Requiring identical export lists would reject some usable alternatives. Accepting every matching filename would admit broken ones.

### A private-library alternative

For the second rewrite we kept the original Nix jq and both matching Nix libraries. We staged them under one root, then changed the following fields.

| Image | New identity or imports | New run path |
| --- | --- | --- |
| `bin/jq` | Imports `@rpath/libjq.1.dylib` and `@rpath/libonig.5.dylib` | `@loader_path/../lib` |
| `lib/libjq.1.dylib` | ID `@rpath/libjq.1.dylib`, imports `@rpath/libonig.5.dylib` | `@loader_path` |
| `lib/libonig.5.dylib` | ID `@rpath/libonig.5.dylib` | None needed for its system dependency |

Reinspection found **zero store paths in the edited load commands**. A scan of the executable still found a configure-options string referring to the original Nix build. That deserves a provenance and behavior review. Its presence alone gives us less evidence of a runtime dependency than the controlled locale experiment did.

The result establishes that the edits fit these files and produced the intended metadata. Whether dyld accepts the result and jq runs correctly is the next experiment. In particular, no previous signature should be assumed valid after an edit.

## Designing a Homebrew backend

This section proposes a general converter for existing outputs. The [experimental builder](homebrew.md#relocate-an-existing-nix-build) implements one policy for CLI executables with system and private libraries. It adds no commands or fields to [the current CLI](cli.md). For a general converter we can preserve the familiar `analyze` → `resolve` → `build` workflow, with `package` calling the same functions. The important change is to let each step choose the right implementation for its input.

### Separate the source, the binary and the destination

Today those choices line up almost perfectly. The source is a Nix output, the files are Linux ELF and the destination is Debian. A second backend makes it clear why they should be separate.

| Responsibility | Existing example | Darwin and Homebrew proposal |
| --- | --- | --- |
| Collect the input | [Nix closure](../src/nix-closure.nu) and the selected output tree | Reuse Nix metadata for Darwin outputs. Add a separate reader for installed Homebrew kegs. |
| Inspect each file | [ELF parser](../src/elf.nu) | Mach-O parser returning records for each slice, plus scripts, resources and links |
| Select providers | [Bookworm indexes](../src/contents.nu) and [Debian resolver](../src/resolve.nu) | Public macOS interfaces, specific formula installations or private copies, subject to deployment policy |
| Plan the layout | [Debian paths](../src/build.nu) and multiarch tuples | Relative layout inside an upstream archive or the paths of a Homebrew keg |
| Edit staged files | `patchelf` | Mach-O install names, library IDs and run paths, followed by signing as appropriate |
| Deliver and verify | `dpkg-deb` and a clean Bookworm container | A cask and signed archive, or a formula and bottle, tested in a clean Mac environment |

A useful first change in Nushell would be to extract the file inventory and staging logic from [analysis](../src/analyze.nu) and [building](../src/build.nu). Keep structured records, argument-based command execution, deterministic ordering, explicit errors, temporary directories and tests that the source stays unchanged. Select the inspector by file contents. Select the package writer by the requested destination. Putting an ELF file inside a keg does not make it a Mac executable.

Keep the Nix flake as the entry point for development. The [flake](../flake.nix) already exposes macOS packages, a development shell and checks for `aarch64-darwin`. Linux could run parser tests against captured headers and LLVM-based fixtures. Native jobs would use the Apple tools required for signing and deployment tests. Keep credentials and distribution signing outside the reproducible, unsigned build.

### Record an observation once and a decision per target

The [current validator](../src/manifest.nu) requires one architecture, ELF fields such as `elf_type` and `glibc_version_needed`, and a Debian-shaped resolution. Making those fields nullable for every new platform would make a missing value ambiguous. A future format could identify the format explicitly and validate separate ELF and Mach-O records.

Keep three documents logically distinct, even if the implementation stores them together.

1. **Inventory.** Record each original file's digest, mode, path and origin, or a link's target. For each executable image record the format, CPU, platform, minimum OS, library requests, symbol requirements, paths and any unclassified references. Preserve the original install names.
2. **Resolution plan.** Identify the inventory by digest. Specify the destination, supported OS versions, slices, dependency policy and package manager inputs. Record each candidate and why it was chosen or rejected. List the expected edits and the party responsible for updating each library.
3. **Verification record.** Identify the actual artifact and installed files tested. Record which dependencies loaded, the machine and OS, the tests performed and any remaining unknowns. An untested target stays untested when another target passes.

Here is an illustrative **fragment of a resolution plan** for one arrow in the jq diagram. It uses observations from the lab. Version 1 cannot read this record.

```json
{
  "target": { "platform": "macos", "arch": "arm64", "oldest_os": "14.0" },
  "consumer": "lib/libjq.1.dylib",
  "load_command": "LC_LOAD_DYLIB",
  "library": "libonig.5.dylib",
  "candidate": {
    "formula": "oniguruma",
    "version": "6.9.10",
    "bottle_tag": "arm64_sequoia",
    "minimum_os": "15.0",
    "required_names": 9,
    "missing_names": [],
    "rejected_because": "The provider requires macOS 15.0"
  },
  "decision": {
    "source": "original Nix library",
    "destination": "lib/libonig.5.dylib",
    "new_install_name": "@rpath/libonig.5.dylib",
    "update_owner": "publisher",
    "native_verification": "pending"
  }
}
```

The nine names belong to `libjq`. The executable has its own request for `_onig_set_parse_depth_limit`, bringing the total to ten. Both consumers must reach the intended instance of the library. A full record would include the names themselves, exact input digests and the evidence behind each decision. A macOS 15 plan could reconsider the bottle without analyzing the Nix input again.

### Plan all edits before writing any bytes

Start with the process entry points. For each one, evaluate the dependency chain in the context of that executable. A plugin loaded by two hosts can see two different meanings of `@executable_path`. Even a single host may reach the same library along paths with different run paths.

```text
For each entry point and supported slice
    Visit each load command with its original importer and run paths
    Identify the original provider and the symbols bound to it
    Consider system, package-managed and private providers allowed by policy
    Reject incompatible platforms, slices, deployment floors and interfaces
    Record the selected provider and visit its dependencies
    Report unresolved or conflicting requirements with the full chain
For each proposed output image
    Reconcile all users of that image and plan one layout
    Simulate lookup in that layout and compare with the selected providers
    Require a decision for remaining resource, script and plugin references
```

Use a work list and track visited images by identity, slice, entry point and effective search context. Detect cycles on the active chain. If two valid chains demand incompatible edits to one image, report both. A first implementation can reject that layout. Picking whichever candidate appeared first would make behavior depend on traversal order.

A resolver needs a distinct outcome for a documented optional dependency. A weak import can be absent when the program has a tested fallback. A required import with no provider must stop the build. For re-exports, follow the chain to the provider of the requested name. If the tool cannot interpret the binding, preserve the original dependency under a reviewed policy or require a rebuild.

### Stage a complete tree and read it back

Copy only approved inputs into a private tree, check modes and links, and verify that the bytes still match the inventory. Plan for collisions when unrelated providers have the same basename. Preserve a library's versioned links where consumers rely on them. A plugin's directory, a helper invoked by name and a message catalog are part of the tree even though no load command identifies them.

For Mach-O files, Apple's [`install_name_tool` manual](https://raw.githubusercontent.com/apple-oss-distributions/cctools/main/man/install_name_tool.1) describes the edits.

- Use `-change old new` on **each consumer** of a relocated library.
- Use `-id new` on the **library** if its published identity needs to change.
- Add or delete run paths with `-add_rpath` and `-delete_rpath` according to the planned search order. Remove obsolete store paths, including ones that no current import happens to use.

Longer load commands need space in the header. If the edit will not fit, relink with suitable padding such as `-headerpad_max_install_names` or choose another layout. After editing, reparse every slice. Compare the observed commands with the plan, including unchanged system references. An editor can succeed without changing an unmatched name. Check scripts, embedded paths, plugin discovery, locale data and other resources again. A global `DYLD_LIBRARY_PATH` on the test machine can hide a broken installation.

### Decide who owns the final signature

Changing a load command changes signed code. A pre-existing `LC_CODE_SIGNATURE` entry cannot establish that the edited file has a valid signature. Apple documents the [signing requirement on Apple silicon](https://developer.apple.com/documentation/macos-release-notes/macos-big-sur-11_0_1-universal-apps-release-notes/). An ad hoc signature can support local testing but carries no publisher identity.

For **publisher-owned distribution**, finish the layout and all edits first. Sign nested code from the inside out, including private libraries and helpers, and verify the final product. For a Developer ID release outside the Mac App Store, plan for the appropriate Developer ID Application identity, hardened runtime, secure timestamp, notarization and a Gatekeeper test of the downloaded product. The distribution container affects how a ticket can be attached. Follow Apple's [code signing guidance](https://developer.apple.com/library/archive/technotes/tn2206/) and [notarization workflow](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

The choice of libraries and the signing policy interact. Under the usual hardened runtime [library validation rules](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.disable-library-validation), code loaded by the process generally needs an Apple signature or the same Team ID as the host. An independently updated Homebrew library may fail that check despite satisfying every imported symbol. Prefer system interfaces or approved private libraries signed with the product. Treat any requested exception as a separate security decision.

For a **Homebrew-managed formula**, Homebrew can change load commands while relocating a bottle and [re-sign modified files](https://github.com/Homebrew/brew/blob/HEAD/Library/Homebrew/extend/os/mac/keg_relocate.rb). Inspect the installed keg. A requirement that an upstream Developer ID signature survive intact would constrain those edits.

### Deliver through a tap

A [team tap](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap) gives the prototype a controlled place to test installation and upgrades. Choose one of two experiments.

* **Cask experiment.** Start with our own small, system-library-only Mac CLI. Produce a versioned, signed archive containing `bin/tool`. Record its final SHA-256, download URL, version, architecture and minimum OS in the cask. Use the [`binary "bin/tool"` artifact](https://docs.brew.sh/Cask-Cookbook) to expose the command. Check the real executable behind the installed link. The [Zstandard cask](homebrew.md#relocate-an-existing-nix-build) also preserves the relative paths between `bin/` and `lib/` for a private library.
* **Formula experiment.** Use a source build with declared `depends_on` entries and a `test do` block that exercises the dependency. Build with `brew install --build-bottle` and create the bottle with `brew bottle`, each with the formula name. Record the generated bottle metadata and test installation from those bytes on a fresh machine. Follow the [bottle workflow](https://docs.brew.sh/Bottles) for each platform. Check that the test actually used the bottle, since a successful source rebuild would answer a different question.

The first experiment tests whether we can preserve a chosen Nix build. The second tests how far the analysis can automate a native recipe. There is value in both results even if only the first one reuses the original machine code.

## What a Mac must verify

The checks below are proposed acceptance criteria. They have **not** been run on macOS. The Linux lab establishes what is written in the files. A clean Mac establishes what is loaded and how the installed program behaves.

Use a fresh Mac or macOS VM for the oldest supported system and another for a current system. For Apple silicon, [Apple's Virtualization framework](https://developer.apple.com/documentation/virtualization/virtualize-macos-on-a-mac) supports installing a macOS guest from an Apple restore image on a compatible Mac. That guest supplies the operating system, dyld, shared cache and signing services that the [Linux emulation test](#what-we-actually-emulated) lacks.

Start without Nix, unrelated Homebrew packages, custom library search variables or an existing copy of the program. Test each advertised architecture. Record the OS build, CPU, Homebrew version, prefix, installer input digest and dependency versions.

| Test | How to run it | Passing evidence |
| --- | --- | --- |
| Install the artifact | Install the fully qualified cask or formula from the test tap. Capture the download and installation log. | The intended archive or bottle was used. All required dependencies were installed. |
| Inspect the actual files | Resolve the public command's symlink. Use `lipo -archs`, `otool -arch all -L` and `otool -arch all -l` on the executable, helpers and libraries. | Each supported slice is present and targets macOS. Platform minimums fit the support claim. No required path refers to an old keg, placeholder, build directory or Nix store. |
| Check the selected providers | For an installed formula run `brew linkage --test` and `brew test` with its name. Inspect the images actually loaded during the functional test with native tooling. | The expected system, private or formula libraries load. The test cannot accidentally use an undeclared installation. |
| Verify distribution | For publisher-signed software, run `codesign --verify --strict` on each delivered code object and inspect the signing identity. Test the normal download and launch path on a clean system. | Expected identity and entitlements, valid nested signatures and successful platform policy checks for the intended distribution method |
| Exercise behavior | Launch from an unrelated directory through the public command. Test resources, locales, subprocesses and plugins as applicable. | Output, error handling and exit status match the intended release. No original build tree is available. |
| Test changes over time | Upgrade a managed dependency, then upgrade, reinstall and uninstall the tool. Retest after each applicable operation. | The declared support policy holds after upgrades. Uninstallation removes the command and leaves unrelated kegs intact. |

The [Homebrew manual](https://docs.brew.sh/Manpage) describes `linkage` for installed formula kegs. A cask test should directly check the installed files and exercise the public command. Apple's [distribution testing guidance](https://developer.apple.com/documentation/security/resolving-common-notarization-issues) explains why checking a signature locally and validating a downloaded release are distinct tasks.

For the private jq experiment, the test should run the regular-expression engine. In the following shell example, set `tool` to the exact command installed from the test artifact. An unrelated jq on `PATH` would invalidate the result.

```sh
printf '%s\n' '"arm64"' | "$tool" -e 'test("^arm[0-9]+$")'
printf '%s\n' '"intel"' | "$tool" -e 'test("^arm[0-9]+$")'
```

The first invocation should print `true` and exit 0. The second should print `false` and exit 1. A check that accepts any nonzero exit for the second case could miss a loader failure.

Run negative controls in disposable copies as well. Withhold the private Oniguruma library and verify the program cannot silently fall back to another installation. Ask the resolver for macOS 14 with only the measured macOS 15 provider and require a clear rejection before packaging. Deliberately omit one required architecture from a library and check that the error identifies the consumer and slice. These failures make the successful cases more informative.

## Using Homebrew as the source

What if Homebrew produced the build we want to keep? We can test part of this question today by changing just one variable. Keep Linux, ELF, GNU Hello 2.12.3 and Debian Bookworm. Replace the Nix build with a [Homebrew Linux bottle](https://github.com/Homebrew/homebrew-core/blob/fe81358b6d9b5d948df17cbeb60780ffd06586ce/Formula/h/hello.rb).

### A working Homebrew Linux to Debian conversion

We extracted the `bin/` and `share/` trees from the checksum-verified `x86_64_linux` and `arm64_linux` bottles. The current CLI accepts an ordinary directory, so we could supply the package name, version and description ourselves. The [Linux bottle experiment](retargeting-lab.md#convert-homebrew-linux-bottles) uses the same converter and Debian fixtures as the Nix experiment.

| Field on amd64 | Nix output | Homebrew Linux bottle | Both converted packages |
| --- | --- | --- | --- |
| Interpreter | `/nix/store/…/lib/ld-linux-x86-64.so.2` | `@@HOMEBREW_PREFIX@@/lib/ld.so` | `/lib64/ld-linux-x86-64.so.2` |
| Search path | `DT_RUNPATH` into the store | `DT_RPATH` with three Homebrew placeholder paths | `DT_RUNPATH` with Debian library directories |
| Direct library | `libc.so.6` | `libc.so.6` | `libc.so.6` |
| Highest required glibc tag | `GLIBC_2.34` | `GLIBC_2.34` | Debian dependency `libc6 (>= 2.34)` |

The Homebrew-derived amd64 package installed with `dpkg` in a network-isolated Bookworm container with neither Nix nor Homebrew present. The program printed `Hello, world!` and reported version 2.12.3. We also ran the formula's own behavioral check. `hello --greeting=brew` printed `brew`. The arm64 bottle again required both `libc.so.6` and `ld-linux-aarch64.so.1`, which resolved to a single `libc6` dependency.

The original translation problem also appears in this Homebrew build. The Nix-specific path check deliberately skips it. This time the path was `/home/linuxbrew/.linuxbrew/Cellar/hello/2.12.3/share/locale`. With the catalog installed under `/usr/share/locale` the greeting stayed in English. Exposing the catalog at the original Homebrew path inside the disposable container restored French.

**Why did the existing code work at all?** It reads the ELF fields and replaces the interpreter and search paths with the target values. It never needs to expand `@@HOMEBREW_PREFIX@@` for this executable. A dependency encoded as an absolute path in `DT_NEEDED`, a shell wrapper or the locale string lies outside that operation. We selected two trees manually, supplied the metadata and tested one utility. There is no general bottle importer in v0.1.

### From a Mac keg to a managed Mac

Suppose an organization already has a formula that produces the desired native Mac executable. It wants to deploy that tool on managed Macs without requiring a Homebrew installation on every machine.

An installed keg shows what Homebrew actually put on disk. An uninstalled bottle may still contain placeholders and may require installation steps. Record the exact formula revision, bottle tag and checksum when available, install receipt, platform, prefix and package versions before any upgrades. These [Homebrew commands](https://docs.brew.sh/Manpage) provide a starting inventory on the source Mac.

```sh
brew --prefix
brew --cellar
brew --prefix jq
brew info --json=v2 jq oniguruma
brew list --verbose jq
brew deps jq
brew linkage jq
```

Resolve each opt symlink to its concrete versioned keg. Capture files, modes, links and digests there. Correlate each load command with the owner of the resolved file and compare the result with Homebrew's records. Dependency listings help identify likely providers. They cannot describe every path assembled at runtime or every plugin a user may load.

Treat references into the source Cellar and Homebrew prefix much as we treat Nix store paths. Some are editable load commands. Others point at configuration, a certificate directory, a Python environment or a helper program. A symlink into another keg is a dependency decision. Following it blindly can quietly copy a large part of the original installation.

### Let the destination determine the next step

| Input and intended use | Plausible approach |
| --- | --- |
| macOS keg → managed Macs without Homebrew | Keep compatible Apple interfaces, bundle permitted private libraries, prepare a relocatable layout, sign and test the new CLI or installer independently. |
| macOS keg → Nix on Darwin | Prefer a derivation built from source. If importing binary artifacts, pin them, map dependencies to Darwin store outputs, fix paths in the new output and verify its closure and signatures. This creates a new Nix object. |
| [Homebrew on Linux](https://docs.brew.sh/Homebrew-on-Linux) → Debian | Reuse ELF analysis as in the Hello experiment. Check the actual interpreter, glibc requirements, paths and providers for each new input. |
| Mac keg → Debian, or Linux output → macOS | Obtain a native build for the destination OS. Source metadata, packaging knowledge and behavioral tests can survive the change. |
| Existing formula → another Homebrew installation | Prefer Homebrew's normal install and bottle workflow when it already meets the deployment goal. |

## Where the idea leads

### A portability report is useful even when conversion fails

An early deliverable could be a report in CI that compares a proposed release with the last one. It could identify a newly introduced GLIBC requirement, a missing arm64 slice, an absolute locale path or a library that raised the minimum OS. The best diagnostic includes the chain that led to the decision and a concrete way forward.

```text
Requested: macOS 14.0, arm64
Path:      bin/jq → lib/libjq.1.dylib → libonig.5.dylib
Candidate: oniguruma 6.9.10, arm64_sequoia
Result:    all 9 names for this consumer found, minimum OS 15.0
Action:    select a provider built for 14.0, retain the original library,
           or revise the supported OS range and retest
```

That report could be generated before a package writer exists. A build team can use it to decide whether to change a compiler option, replace a dependency, split a release or maintain a native recipe.

### Improve the producer and the destination together

The [project roadmap](roadmap.md) suggests several applications in increasing order of scope.

| Work | What the experiments suggest | Useful acceptance test |
| --- | --- | --- |
| Debian library packages | Extend the [one-library preview](debian-libraries.md) to multiple providers and versioned imports. Compare with [Debian shared library policy](https://www.debian.org/doc/debian-policy/ch-sharedlibs.html). | Add a client that needs a new symbol and show that it rejects an older provider. |
| Nix build hooks | Ask the build to emit relative resource lookup, relocatable library references and an explicit inventory of plugins and data files. | Pinned Hello prints French from the installed catalog with no store and no diagnostic link. |
| Another Linux package manager | Reuse ELF facts where the target ABI matches. For RPM, use the target's [dependency generation](https://rpm.org/docs/latest/manual/more_dependencies.html) and its own `Provides` and `Requires` semantics. | Install in a clean target distribution, then compare the loaded providers with the plan. |
| Darwin and Homebrew research | Start with read-only analysis, continue with a signed single-tool cask and add private libraries one case at a time. | The actual installed tool passes the [Mac acceptance tests](#what-a-mac-must-verify), including a dependency upgrade or a signed private-library update. |
| Alpine and musl | Treat the C runtime as part of the ABI. [Alpine uses musl](https://www.alpinelinux.org/about/). Plan for a musl build when the only available payload requires glibc interfaces. | Reject an incompatible input early, then demonstrate the same behavior with a compatible build. |

The Homebrew work is a research direction without a scheduled release. It could inform the backend interface before the project commits to supporting another OS.

For production use, provider provenance matters as much as provider selection. The current Debian downloader checks compressed data and caches index pairs. It does not authenticate an APT repository. A stronger resolver should use an authenticated, dated snapshot, check the selected indexes against signed release metadata and record the identities of the exact providers it examined. [APT's trust model](https://manpages.debian.org/bookworm/apt/apt-secure.8.en.html) is the relevant starting point. Likewise, record the Homebrew recipe revision and bottle digest, then check the installed result after relocation. A moving package name cannot reproduce a past decision by itself.

### What a retargetable archive would contain

Imagine a release that carries one upstream version, its provenance and tests, plus several independently built payloads. Two compatible glibc-based distributions might share a Linux payload. Debian amd64 and arm64 need separate machine code. A Darwin payload can contain one or more native Mac slices. The following layout illustrates the idea. It is **not a supported archive format**.

```text
release/
├── inventory.json                origins, file digests, modes, links and licenses
├── payloads/
│   ├── linux-x86_64-glibc/       executable, data and private libraries
│   ├── linux-aarch64-glibc/
│   └── macos-arm64/
├── requirements/                 per-image ABI, paths and resource needs
├── plans/                        decisions tied to specific target snapshots
└── tests/                        behavior expected from each installed product
```

A target builder would choose a compatible payload, validate the inventory, resolve the remaining dependencies and produce an ordinary package. If the archive must support offline conversion, include all private inputs and the necessary verified metadata, or specify exactly which external snapshots must already be present. Keep an independently verifiable record of each output and its tests.

Release engineering would then involve three kinds of change.

* **The producer changes.** An upstream patch, new compiler or new build flag can change interfaces and resource paths. Recompute the inventory and invalidate plans tied to the old digest.
* **The destination changes.** An updated library or OS can invalidate a provider decision while the original payload stays identical. Re-evaluate the affected plans and run the dependent tests.
* **The distribution artifact changes.** Packaging, relocation, signatures and timestamps can change the final bytes. Compare normalized unsigned artifacts for reproducibility, then identify and verify each signed result separately.

Late resolution is most useful when the destination can make a choice without breaking the delivery contract. An administrator might select a reviewed Linux repository snapshot at package build time. A publisher-signed Mac program usually needs its final code edits completed before signing. The archive can support both by allowing each destination to decide when its plan becomes fixed.

### A practical next experiment

On Linux, extend the passing translation and library tests to more applications with multiple resource directories and new symbol requirements. On macOS, [install the gojq and Zstandard casks](homebrew.md#try-it-on-a-mac) on a clean Mac. Run the [installed-cask checks](../tests/verify-macos.sh) to verify the signed files, JSON query, compression round trip and private library selected by dyld.

If maintaining the edits and provider tests costs more than a native recipe, use the recipe and keep the analysis as a release check. Where several environments can share a tested build, the same evidence can justify reuse. In either case, the maintainer can explain which bytes were shipped, where every required library comes from, who updates it and what the installed program has actually demonstrated.
