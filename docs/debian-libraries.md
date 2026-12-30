# Debian runtime libraries and upgrades

Can a client built by Nix use a new library installed by Debian without rebuilding the client? The preview packages the two independently. Debian's package dependencies govern installation. The ELF loader follows the shared object's name, or SONAME, at runtime.

## Run the example

From this checkout on a Linux system with flakes enabled, run these commands. The build uses a small pinned mirror and requires no network after the dependencies have been realized. The installation test needs Podman and the Bookworm image.

```sh
nix build .#debian-demo -o result-debian
nix develop -c dpkg-deb -I result-debian/library.deb shlibs
nix develop -c dpkg-deb -I result-debian/upgrade.deb symbols
nix develop -c dpkg-deb -f result-debian/client.deb Depends
nix run .#debian
```

| File | Debian package | What to observe |
| --- | --- | --- |
| `hello.deb` | `hello` 2.12.3 | Full GNU Hello, including installed [translations](retargeting.md#a-working-binary-with-a-broken-feature) |
| `library.deb` | `libuphello1` 1.0 | Exports `uphello_message` |
| `client.deb` | `uphello` 1.0 | Needs `libuphello.so.1` and declares `libuphello1 (>= 1.0)` |
| `upgrade.deb` | `libuphello1` 1.1 | Keeps the old export, changes the greeting and adds `uphello_revision` |

The [test](../tests/verify-libraries.sh) first asks Debian to configure the client without its library. The expected failure establishes that the dependency matters. After installation the program prints `Hello from libuphello 1.0`. Upgrading only the library changes that to `Hello from libuphello 1.1`. The SHA-256 of `/usr/bin/uphello` stays the same. The test checks the loader cache, removes the packages and checks that the cache entry disappears. It also exercises an actual Nix build of Oniguruma with a separate program calling `onig_version()`.

`nix run .#integration` repeats the test against the live Bookworm indexes. It compares the resulting four demo archives to the sandbox build. The demo packages are local test artifacts. Review names, versions, rights to redistribute, licenses and conflicts with installed packages before distributing any converted software.

## Build the packages yourself

Run this Bash example at the repository root. It uses the flake's [library fixtures](../tests/debian-fixtures.nix) and writes the results to a fresh directory. For live resolution remove `--mirror "$TEST_MIRROR"`.

```bash
nix develop -c bash -euo pipefail <<'BASH'
work=$(mktemp -d)
echo "Packages in $work"
cd "$work"
export SOURCE_DATE_EPOCH=1700000000 XDG_CACHE_HOME="$work/cache"
opts=(-t bookworm --mirror "$TEST_MIRROR")
"$UNPATCHELF" analyze "$LIBRARY_V1" -o library.json
"$UNPATCHELF" resolve library.json "${opts[@]}" --library -o library-plan.json
"$UNPATCHELF" build library-plan.json -o library.deb
"$UNPATCHELF" package "$LIBRARY_CLIENT" "${opts[@]}" \
  --provider library.deb -o client.deb
"$UNPATCHELF" package "$LIBRARY_V2" "${opts[@]}" \
  --library --previous library.deb -o upgrade.deb
dpkg-deb -c library.deb
dpkg-deb -I upgrade.deb symbols
"$UNPATCHELF" package "$ONIG_LIBRARY" "${opts[@]}" \
  --library --version "$ONIG_VERSION-1" -o onig.deb
"$UNPATCHELF" package "$ONIG_CLIENT" "${opts[@]}" \
  --provider onig.deb -o onig-client.deb
dpkg-deb -f onig-client.deb Depends
BASH
```

### Decide what belongs in the runtime package

`analyze` inventories all input files as usual. `resolve --library` selects exactly one dynamic shared object with a versioned `libNAME.so.MAJOR` SONAME, no interpreter and a real filename equal to the SONAME or followed by numeric version components. For a directory it must be directly in `lib/`. To disambiguate a directory with several libraries, analyze one file and supply `--name` and `--version` at build time.

The preview derives a directory package's default name from the SONAME. For example `libonig.so.5` becomes `libonig5`. A stem ending in a digit gets a separator, e.g. `libfoo2.so.1` becomes `libfoo2-1`. Verify names and versions, especially on split Nix outputs. Use `--name` or `--version` at build time for overrides. The convention follows the [Debian shared library policy](https://www.debian.org/doc/debian-policy/ch-sharedlibs.html).

Only the selected library contributes dependencies. Headers, `.la` files, static archives, other executables, unversioned linker links and data files are omitted. This makes it possible to package a library even when its unselected `.la` file contains Nix paths. Libraries that need extra data or plugins require additional packaging work.

[The builder](../src/library.nu) rechecks the staged ELF against the analysis. It clears the old search string before removing its dynamic tag. The real file has mode `0644`, with a relative SONAME link when needed. On amd64 the example installs these entries.

```text
/usr/lib/x86_64-linux-gnu/libuphello.so.1 -> libuphello.so.1.0
/usr/lib/x86_64-linux-gnu/libuphello.so.1.0
```

The control archive sets `Section: libs` and `Multi-Arch: same`. It includes an `activate-noawait ldconfig` trigger, [versioned shlibs metadata](https://manpages.debian.org/bookworm/debhelper/dh_makeshlibs.1.en.html) and a symbols file.

### Connect a client and check upgrades

`resolve --provider library.deb` accepts one trusted local archive in this format. It extracts it in a private directory with `dpkg-deb`, checks the architecture, package fields, metadata, SONAME link and real ELF, and requires a matching external `DT_NEEDED` entry. The provider wins for that SONAME. Remaining libraries still resolve against Debian. The client conservatively requires at least the supplied package version. The resolved JSON retains the dependency and any closure mapping. The client build does not need the provider archive again.

`build --previous library.deb` requires the same package name, architecture and SONAME, and a strictly newer Debian version. [`dpkg-gensymbols -c1`](https://manpages.debian.org/bookworm/dpkg-dev/dpkg-gensymbols.1.en.html) compares against the earlier symbols file. With the 1.0 baseline, 1.1 produces the following history.

```text
libuphello.so.1 libuphello1 #MINVER#
 uphello_message@Base 1.0
 uphello_revision@Base 1.1
```

Repackaging the 1.0 code as 1.2 against that baseline fails and reports `uphello_revision@Base`. Omitting `--previous` starts a new history. The [offline tests](../tests/test_library.nu) check both outcomes and ensure failed upgrades preserve the earlier package.

### What remains to verify

A matching SONAME and export list cannot detect changed argument types, structure layouts, behavior or all symbol-version requirements. A provider can still be too old for an individual client. Test actual consumers on the target. This preview neither infers a minimal per-symbol dependency for the client nor builds `-dev` packages or an APT repository. It assumes trusted inputs and does not authenticate local archives. Native arm64 installation and multiarch co-installation remain unverified.
