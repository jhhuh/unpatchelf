# Build macOS command-line tools with Nix and install them through Homebrew

**The build host can be Linux.** This flake produces universal Mach-O executables for Apple silicon and Intel Macs. A [Homebrew binary cask](https://docs.brew.sh/Cask-Cookbook#stanza-binary) delivers the files through a local tap. The receiving Mac needs Homebrew. It needs neither Nix nor a compiler to install the package.

There are two ways to supply the Mac code. Both go through [the same flake function](../nix/mk-homebrew-cask.nix).

| Package | Where the machine code came from | Private libraries | Minimum macOS recorded in the files |
| --- | --- | --- | --- |
| `.#homebrew` → `nix-gojq` 0.12.18 | The pinned Go compiler cross-compiled [gojq](https://github.com/itchyny/gojq) from source on Linux | None | 12.0 Monterey |
| `.#homebrew-zstd` → `nix-zstd` 1.5.7 | Nix fetched the two existing [Zstandard Darwin builds](https://github.com/NixOS/nixpkgs/blob/fdc7b8f7b30fdbedec91b71ed82f36e1637483ed/pkgs/tools/compression/zstd/default.nix) from its binary cache | The original `libzstd.1.dylib` for each CPU | 14.0 Sonoma |

The `nix-` prefix lets both commands coexist with ordinary Homebrew installations. The minimums describe the binaries. Homebrew itself may require a newer system.

**Verified on x86_64 Linux.** Both bundles were built and reproduced with remote builders disabled. In an isolated Linux container, Homebrew fetched each cask for both Mac architectures and extracted the original files byte for byte. It rejected damaged archives and refused to install the Mac products on Linux. The Zstandard test reused native Mac code from the cache. No VM or macOS execution was involved.

**Still needs a Mac.** The Darwin flake outputs were evaluated. Native builds, cask installation, Apple's signature verification, Gatekeeper and program execution remain untested. These are local test artifacts with ad hoc signatures. They have no publisher identity or notarization. The [Debian CLI](cli.md) is unchanged.

## Build and transfer

Run from this checkout with Nix flakes enabled. Choose either example or build both. The current lock has outputs for Linux and macOS on x86_64 and AArch64. The pinned nixpkgs warns about future retirement of Intel Mac build hosts. A Linux host can still produce Intel Mac code with Go. For Zstandard, access to the Intel Darwin output is a separate requirement.

```sh
nix build --builders '' .#homebrew-zstd -o result-homebrew-zstd
nix develop .#homebrew -c install -Dm0644 result-homebrew-zstd/nix-zstd-homebrew.tar.gz dist/nix-zstd-homebrew.tar.gz
nix develop .#homebrew -c sha256sum dist/nix-zstd-homebrew.tar.gz
```

```sh
nix build --builders '' .#homebrew -o result-homebrew
nix develop .#homebrew -c install -Dm0644 result-homebrew/nix-gojq-homebrew.tar.gz dist/nix-gojq-homebrew.tar.gz
nix develop .#homebrew -c sha256sum dist/nix-gojq-homebrew.tar.gz
```

Copy the **regular file from `dist/`** to the Mac. A Nix result symlink will usually be broken on the receiving machine. If you plan to run the native checks, copy [`tests/verify-macos.sh`](../tests/verify-macos.sh) alongside it.

Each outer archive holds a Ruby recipe and a checksummed inner archive. The Zstandard example takes about 702 KiB and the gojq example about 3.2 MiB.

```text
nix-zstd-homebrew.tar.gz
├── Casks/nix-zstd.rb
└── artifacts/nix-zstd-1.5.7-macos-universal.tar.gz
    ├── bin/zstd
    ├── lib/libzstd.1.dylib
    └── licenses/LICENSE
```

The [cask template](../nix/mk-homebrew-cask.nix) locates the inner archive using a local `file://` URL relative to its own directory. Both files must move together. The cask checks the digest of the **inner** archive. Compare the **outer** digest with the builder's value from a trusted channel. A digest inside an archive cannot authenticate the sender of that same archive.

## Try it on a Mac

Start in the directory containing the transferred file. These commands use Zstandard. To try gojq instead, set `token=nix-gojq`. Run the tap creation step only once in a fresh test environment. You can put both examples in the same dedicated tap.

```sh
token=nix-zstd
archive="$token-homebrew.tar.gz"
shasum -a 256 "$archive"
tar -xOf "$archive" "Casks/$token.rb"
```

Check the digest and read the recipe before installing. A Homebrew tap can contain executable Ruby. [Homebrew's tap trust guide](https://docs.brew.sh/Tap-Trust) explains the effect of installing a fully qualified cask name. If `local/unpatchelf` is already in use for something else, choose a new tap name throughout. Do not overwrite an existing tap.

```sh
HOMEBREW_DEVELOPER=1 brew tap-new --no-git local/unpatchelf
```

After creating the test tap, unpack and install by name. Repeat the digest, review and installation steps for a second archive if desired.

```sh
tap=$(brew --repository local/unpatchelf) &&
  test -d "$tap" &&
  tar -xzf "$archive" -C "$tap" &&
  brew install --cask "local/unpatchelf/$token"
```

The developer setting applies only to `tap-new`. The `--no-git` option avoids a hosted Git repository. [Homebrew's package policy](https://docs.brew.sh/Homebrew-Package-Policies) requires a package name from a tap for this workflow.

Run a quick check through the public command installed by Homebrew.

```sh
nix-zstd --version
printf 'from Nix\n' | nix-zstd -q -c | nix-zstd -q -d -c
```

For gojq, the query should print `world`.

```sh
nix-gojq --version
printf '%s\n' '{"values":["hello","world"]}' | nix-gojq -er '.values[1]'
```

For a fuller check, run the copied script with Apple's command-line tools installed. Give it the names you installed.

```sh
bash verify-macos.sh nix-zstd
# With both casks installed
bash verify-macos.sh nix-zstd nix-gojq
```

The [native test](../tests/verify-macos.sh) finds the actual file in [Homebrew's Caskroom](https://docs.brew.sh/Manpage#--caskroom-cask-), checks both CPU slices with `lipo`, prints the linkage with `otool` and calls `codesign --verify --strict --all-architectures`. It invokes the public link from an unrelated directory. For Zstandard it compares decompressed data with the input and checks the [dyld trace](https://raw.githubusercontent.com/apple-oss-distributions/dyld/main/doc/man/man1/dyld.1) for the actual file installed next to the executable. An unavailable trace leaves provider selection unverified and fails the test. Save the OS build, architecture and test output.

An ad hoc signature covers content without identifying a publisher. A local signature check and Gatekeeper's decision about a downloaded file are separate. If macOS blocks the file, record the exact error. A release intended for others should go through [Apple's signing and notarization process](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). Finalize the signed files before regenerating the archives and cask digest.

To clean up, uninstall each cask you installed. Remove the tap only if you created it for this experiment and no longer need its contents.

```sh
brew uninstall --cask local/unpatchelf/nix-zstd
# If installed
brew uninstall --cask local/unpatchelf/nix-gojq
# After removing all test casks
brew untap local/unpatchelf
```

## How the build works

### Choose the build machine and the target independently

There are three ways to obtain Mac code from a Linux checkout. The distinction matters when a build works in CI one day and stops working after a cache miss.

| Approach | Where compilation happens | What the Linux machine needs |
| --- | --- | --- |
| Cross-compile from source, as for gojq | On Linux with a compiler that can emit macOS machine code | A supported cross toolchain and the target interfaces used by the program |
| Request cached Nix Darwin outputs, as for Zstandard | On a Darwin builder that originally produced it | A matching trusted cache entry for the exact derivation and its closure |
| Request a native Darwin build | On a Mac configured as a [remote Nix builder](https://nix.dev/manual/nix/stable/advanced-topics/distributed-builds.html) | Access to that builder and the corresponding Nix configuration |

On a Mac, Nix can also run a native Darwin build locally. In every case the input to the Homebrew packaging step must already be suitable for macOS. The [QEMU experiment](retargeting.md#what-we-actually-emulated) deals with Linux executables and plays no role here.

For example, the following command requests the ordinary Apple silicon build of gojq from the locked nixpkgs. On our Linux machine this retrieved an existing cached output. The command would need a suitable builder if the output were unavailable.

```sh
nix build --inputs-from . --builders '' --no-link --print-out-paths \
  nixpkgs#legacyPackages.aarch64-darwin.gojq
```

That executable is a useful comparison. It has a single CPU slice and a Nix store path in its time-zone lookup. The example below builds both slices from the same upstream source and removes the reason for that reference before compilation.

### Compile a portable Nix output

The gojq universal package from [`nix/homebrew.nix`](../nix/homebrew.nix) is independently available as `nix build .#macos-gojq`. Its inputs come from the [project lock](../flake.lock). It reuses the [nixpkgs gojq source and vendored dependency set](https://github.com/NixOS/nixpkgs/blob/fdc7b8f7b30fdbedec91b71ed82f36e1637483ed/pkgs/by-name/go/gojq/package.nix), with the host's pinned Go 1.26.1 compiler. Module resolution runs offline.

1. **Set the target.** [Go's target settings](https://go.dev/doc/install/source) select Darwin and each CPU. With `CGO_ENABLED=0` this project can use the internal linker. No target C compiler or Apple SDK was needed on Linux. A direct attempt to use the pinned `pkgsCross.aarch64-darwin.gojq` instead stopped at `cctools`, which that revision marks as Darwin-only.
2. **Fix the resource lookup at its source.** The [nixpkgs time-zone patch](https://github.com/NixOS/nixpkgs/blob/fdc7b8f7b30fdbedec91b71ed82f36e1637483ed/pkgs/development/compilers/go/tzdata-1.19.patch) inserts a store path in Go's standard library. `-trimpath` removes build paths from metadata but leaves that string literal intact. A [Go build overlay](https://pkg.go.dev/cmd/go#hdr-Compile_packages_and_dependencies) substitutes the unpatched `time/zoneinfo_unix.go` from the corresponding Go source archive for these compilations. The host compiler stays unchanged. The executable retains normal system time-zone lookup.
3. **Join and sign.** `llvm-lipo` combines the two compiled images into an [Apple universal binary](https://developer.apple.com/documentation/apple-silicon/building-a-universal-macos-binary). [`rcodesign`](https://gregoryszorc.com/docs/apple-codesign/stable/apple_codesign_rcodesign.html) signs both slices ad hoc. All executable edits precede signing. The output also contains the upstream, Go and module license and notice files.
4. **Inspect both images.** The images target macOS 12.0 and request `/usr/lib/dyld`, `/usr/lib/libSystem.B.dylib` and `/usr/lib/libresolv.9.dylib`. Disabling cgo still leaves system libraries. The recorded minimum OS is a build property. Runtime support needs testing on the claimed versions.

### Relocate an existing Nix build

Zstandard exercises the part gojq skips. The original `bin/zstd` asks for a versioned symlink in the Nix store, and the library's own ID names its fully versioned file. For each architecture we observed this relationship, with different store hashes.

```text
bin/zstd
    LC_LOAD_DYLIB  /nix/store/<hash>-zstd-1.5.7/lib/libzstd.1.dylib
                                                        │ symlink
                                                        ▼
                   /nix/store/<hash>-zstd-1.5.7/lib/libzstd.1.5.7.dylib
    LC_ID_DYLIB    /nix/store/<hash>-zstd-1.5.7/lib/libzstd.1.5.7.dylib
```

The [Nushell implementation](../nix/relocate-macho.nu) visits the graph for each CPU independently. It checks the file type, architecture, platform and deployment minimum, distinguishes the dynamic loader from library imports and IDs, then follows approved private dependencies recursively. A library must resolve within its original `lib/` directory and its ID must identify that same file. Conflicting providers for one destination stop the build. The tool plans both graphs before changing any bytes.

For a private dependency, the builder stages the original library content under the name the consumer used. [LLVM's install-name editor](https://llvm.org/docs/CommandGuide/llvm-install-name-tool.html) changes each reference and each private library ID. System library requests stay as they were.

```text
bin/zstd
    LC_LOAD_DYLIB  @loader_path/../lib/libzstd.1.dylib
    LC_LOAD_DYLIB  /usr/lib/libSystem.B.dylib

lib/libzstd.1.dylib
    LC_ID_DYLIB    @rpath/libzstd.1.dylib
    LC_LOAD_DYLIB  /usr/lib/libSystem.B.dylib
```

[Apple's dynamic loader](https://raw.githubusercontent.com/apple-oss-distributions/dyld/main/doc/man/man1/dyld.1) expands `@loader_path` relative to the file containing the request. The executable can reach the adjacent `lib/` tree. A library importing another private library uses `@loader_path/<name>` within that same directory. The library's own ID uses `@rpath` as a portable identity. All private requests use direct relative paths, so none requires a run-path search.

For each delivered file, the builder joins the two slices, signs the universal file ad hoc, splits it again and compares its load commands with the plan. The final scan also rejects `/nix/store/` in data outside the load commands. The [jq experiment](retargeting-lab.md#try-two-structural-rewrites) illustrates why this matters. The stock jq 1.8.1 executable retains a configure-options string even after all three library references are fixed. The builder flagged that executable. It cannot establish from bytes alone whether such a string affects a feature.

Inspect the result without Homebrew.

```sh
mac=$(nix build --no-link --print-out-paths .#macos-zstd)
nix develop .#homebrew -c cat "$mac/relocation.json"
nix develop .#homebrew -c llvm-otool -arch arm64 -L "$mac/bin/zstd" "$mac/lib/libzstd.1.dylib"
nix develop .#homebrew -c llvm-otool -arch x86_64 -L "$mac/bin/zstd" "$mac/lib/libzstd.1.dylib"
```

`relocation.json` records the staged paths, SHA-256 of each source slice, final file hashes, CPU, minimum OS, library IDs, imports and signature presence. The report stays in the Nix output. It is separate from the portable archive and from the [Debian v1 manifest](manifest.md).

### Let Homebrew manage installation

The delivery step normalizes archive order, file modes, ownership, timestamps and gzip headers. It hashes the payload, fills in the cask and packages the local tap for transfer. Nix forbids references to other store objects in the delivered package and the universal output.

A [`binary` cask](https://docs.brew.sh/Cask-Cookbook#stanza-binary) lets Homebrew link the tool into the user's command directory. The publisher is responsible for updating the bundled library. Upgrading a separate Homebrew `zstd` formula leaves the private copy unchanged. A [bottle](https://docs.brew.sh/Bottles) is the packaged result of installing a formula. If Homebrew should build the software from source and manage its dependencies, use a formula and its own build and bottle workflow.

## Use the builder in another flake

The public entry point is `unpatchelf.lib.mkHomebrewCask`. Here is a small consumer that uses the same nixpkgs revision as this checkout. Replace the local Git URL with the absolute path of your checkout, save this as `flake.nix` in a new directory and run `nix build` there. Set `system` to the **build host**. The two `inputs` select the **target** code.

```nix
{
  inputs.unpatchelf.url = "git+file:///absolute/path/to/unpatchelf";
  inputs.nixpkgs.follows = "unpatchelf/nixpkgs";

  outputs = { self, nixpkgs, unpatchelf }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in {
      packages.${system}.default = unpatchelf.lib.mkHomebrewCask {
        inherit pkgs;
        token = "nix-zstd";
        binary = "zstd";
        name = "Zstandard";
        description = "Zstandard compression tool with a private copy of libzstd";
        homepage = "https://facebook.github.io/zstd/";
        version = pkgs.zstd.version;
        minimumMacOS = 14;
        inputs.arm64 = "${nixpkgs.legacyPackages.aarch64-darwin.zstd.bin}/bin/zstd";
        inputs.x86_64 = "${nixpkgs.legacyPackages.x86_64-darwin.zstd.bin}/bin/zstd";
        privateLibraries = [ "libzstd.1.dylib" ];
        licenses = "${pkgs.zstd.src}/LICENSE";
      };
    };
}
```

`result/tap` contains the cask and payload. `result/nix-zstd-homebrew.tar.gz` is the transferable archive. The derivation also exposes `.macosPackage` for callers that want the universal files independently. In a second consumer test the same function packaged `xxhsum` 0.8.3 and its `libxxhash.0.dylib` without changes to the implementation. That was a structural check only.

Use trusted inputs for the same program and version. The caller chooses the version, description, Homebrew token and license material. A single license file or a directory of regular notice files is accepted. Include the notices for every bundled library. The build does not infer redistribution rights.

| Builder input | Current scope |
| --- | --- |
| `inputs` | One thin 64-bit Mach-O executable for each of `arm64` and `x86_64`. ELF, other Apple platforms, fat inputs and specialized CPU subtypes are rejected. |
| `minimumMacOS` | Major version 12, 13, 14, 15 or 26. Each image must declare a minimum no later than that major version's first release. For example a requirement of 14.1 fails a 14.0 claim. |
| `privateLibraries` | Exact list of approved dylib basenames, default empty. Both architectures must use every listed name. Only absolute Nix store loads directly in `lib/` are bundled. The tool keeps the original provider for that CPU. |
| Other imports | Ordinary `/usr/lib/lib*.dylib` imports are preserved. No lookup against a Mac system cache is performed. Existing `LC_RPATH`, weak loads, re-exports, frameworks and unknown commands are outside this implementation. |
| Signatures | Unsigned or simple ad hoc input only. The builder refuses certificate-signed or entitled inputs. Output is signed ad hoc for local tests. |

The tool cannot infer whether plugins, locale files, environment variables or dynamically constructed paths are required at runtime. It packages the selected executable, approved libraries and license files. It omits helper scripts, shell completions and unrelated commands from the original output. See the [backend proposal](retargeting.md#designing-a-homebrew-backend) for more general resolution policies.

## Reproduce the checks

```sh
nix flake check
nix build --no-link .#homebrew-zstd-check
nix build --rebuild --builders '' --no-link .#macos-gojq .#macos-zstd
nix build --rebuild --builders '' --no-link .#homebrew .#homebrew-zstd
nix run .#homebrew-test
```

The default checks exercise gojq and an [SDK-free Mach-O fixture](../tests/macho.nix) with a transitive library dependency. They need no cached Mac outputs. Nine rejection cases cover an unapproved library, wrong CPU, iOS, mismatched library ID, an already universal input, major and minor OS mismatches, an unsupported run path and an embedded data path. These expected failures check the diagnostic as well as the exit code.

The separate `homebrew-zstd-check` needs the real Darwin outputs. The [archive test](../tests/check-homebrew.sh) unpacks both layers, checks the recipe and checksum, compares the files with the Nix output and examines each slice's loader, dependencies and minimum OS. On Darwin it also invokes the tools through a temporary symlink. The native branches remain untested here.

The following code-page counts matched their ad hoc signature records in the tested builds.

| File | arm64 | x86_64 |
| --- | ---: | ---: |
| `bin/gojq` | 978 | 1,044 |
| `bin/zstd` | 49 | 43 |
| `lib/libzstd.1.dylib` | 157 | 184 |

The separate `rcodesign verify` command returned a CMS parsing error for every slice. These signatures have no certificate-backed CMS content and that command warns that its verification can be misleading. The matching page hashes establish content integrity only. Check with Apple's `codesign` before relying on this build.

The opt-in [Homebrew integration test](../tests/verify-homebrew.sh) runs on x86_64 Linux with Podman. Its first run downloads a large pinned Homebrew image. With networking disabled in the container, Homebrew 7.0.24 creates a local tap, fetches both casks for Sonoma on both architectures, unpacks each payload and checks every Mach-O file against its Nix output. The tests also require a damaged archive and a Linux installation to fail. No tap or Homebrew configuration is installed on the host.
