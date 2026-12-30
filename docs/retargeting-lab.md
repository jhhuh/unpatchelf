# Lab · Inspecting one release across packaging systems

**To produce a Mac executable with Nix and install it via Homebrew**, use the [gojq cross-build and cask guide](homebrew.md). This lab studies the inputs and the reverse Homebrew Linux → Debian workflow.

This is the reproducible companion to [From Nix builds to native packages](retargeting.md). It uses pinned Linux and Darwin outputs, the project's small Debian mirror and five public Homebrew bottles. You can inspect a Mac executable on Linux and test edits on disposable copies. The [last conversion](#convert-homebrew-linux-bottles) uses Linux ELF files from Homebrew as inputs to the existing Debian converter. The Mac experiments stop before signing and execution.

## Setup

Run `nix develop -c bash` from the checkout on x86_64 Linux, then run the Bash blocks in order in that shell. The optional container tests need working Podman. The samples need access to the Nix binary cache and the Homebrew registry. The Nix inputs come from the [project lock](../flake.lock) at nixpkgs revision `fdc7b8f7b30fdbedec91b71ed82f36e1637483ed`. If a later lock changes the binaries, revisit the observations before drawing conclusions.

The [flake](../flake.nix) exposes `lab-samples` and `lab-qemu` on x86_64 Linux. These optional builds keep the foreign samples and emulator out of the CLI and its test dependencies. The first build gathers a native LLVM toolchain and the foreign binaries in one temporary directory of symlinks. It relies on cached foreign outputs. A cache miss may require a suitable builder. The final emulation test uses the second build.

```bash
set -euo pipefail
export LC_ALL=C
work=$(mktemp -d)
project=$PWD
echo "Lab files live in $work"
nix build .#lab-samples --out-link "$work/samples"
cd "$work"
export XDG_CACHE_HOME="$work/cache" SOURCE_DATE_EPOCH=1700000000
export PATH="$work/samples/llvm/bin:$PATH"
arm=$(realpath samples/linuxArm)
mac=$(realpath samples/macArm/bin/hello)
jq_bin=$(realpath samples/jqBin/bin/jq)
jq_lib=$(realpath samples/jqLib/lib/libjq.1.dylib)
onig=$(realpath samples/onig/lib/libonig.5.dylib)
```

## Linux conversion

Compare both Linux inputs. On the locked arm64 build, `ld-linux-aarch64.so.1` occurs in DT_NEEDED as well as in the interpreter path. Both libraries resolve to `libc6`. The [optional emulation test](#optional-arm64-execution-under-qemu) uses the arm64 archive later.

```bash
for input in "$HELLO" "$arm"; do
  readelf -Wd "$input/bin/hello" | grep -E 'NEEDED|RUNPATH|RPATH'
  "$UNPATCHELF" package "$input" -t bookworm --mirror "$TEST_MIRROR" \
    -o "$(basename "$input").deb"
  dpkg-deb -f "$(basename "$input").deb" Architecture Depends
done
deb="$work/$(basename "$HELLO").deb"
dpkg-deb -x "$deb" root
patchelf --print-interpreter root/usr/bin/hello
patchelf --print-rpath root/usr/bin/hello
strings -a root/usr/bin/hello | grep -Fx /usr/share/locale
if grep -aFq /nix/store/ root/usr/bin/hello; then exit 1; fi
```

### Optional locale control

The slim image normally excludes most locale files at install time. Include them for this installation. Check the translations on a fresh filesystem with no diagnostic link to the old Nix prefix. The [original failure and guarded fix](retargeting.md#a-working-binary-with-a-broken-feature) explain why this feature needs a separate test.

```bash
podman run --rm --network=none -v "$deb:/tmp/hello.deb:ro" \
  docker.io/library/debian:bookworm-slim sh -eu -c '
    dpkg --path-include="/usr/share/locale/*" -i /tmp/hello.deb
    test -s /usr/share/locale/fr/LC_MESSAGES/hello.mo
    test ! -e /nix/store
    test "$(LC_ALL=C /usr/bin/hello)" = "Hello, world!"
    export LC_ALL=C.UTF-8
    test "$(LANGUAGE=fr /usr/bin/hello)" = "Bonjour, le monde !"
    test "$(LANGUAGE=de /usr/bin/hello)" = "Hallo, Welt!"
    test "$(LANGUAGE=ko /usr/bin/hello)" = "안녕하세요, 여러분!"
    test ! -e /nix/store'
```

## Read the Darwin outputs

`llvm-otool -L` summarizes library references. The full load commands distinguish a library's own ID from its imports. Inspect both the platform minimum and SDK. An `LC_CODE_SIGNATURE` command indicates the presence of signature data. It says nothing about the signature's validity.

```bash
llvm-otool -L "$mac" "$jq_bin" "$jq_lib" "$onig"
llvm-otool -l "$mac" | grep -E 'LC_(LOAD|BUILD|CODE)| name |platform|minos|sdk'
llvm-objdump --macho --private-header "$mac"
```

### Optional Intel Mac comparison

The experimental Intel sample uses the same locked nixpkgs through `--inputs-from`. At this revision nixpkgs warns about the future retirement of `x86_64-darwin`. The lab keeps this sample separate so that a change to Intel availability cannot break the Linux flake checks. Compare the CPU type and the two library requests with the arm64 sample.

```bash
nix build --inputs-from "$project" --out-link "$work/macIntel" \
  nixpkgs#legacyPackages.x86_64-darwin.hello
llvm-otool -L macIntel/bin/hello
llvm-otool -l macIntel/bin/hello | grep -E 'LC_(LOAD|BUILD|CODE)| name |platform|minos|sdk'
llvm-objdump --macho --private-header macIntel/bin/hello
```

## Compare actual bottles

These are **specific snapshots** of the `arm64_sequoia` bottles. Checksums come from the pinned formula definitions for [Hello 2.12.3](https://github.com/Homebrew/homebrew-core/blob/fe81358b6d9b5d948df17cbeb60780ffd06586ce/Formula/h/hello.rb), [jq 1.8.2](https://github.com/Homebrew/homebrew-core/blob/5d4b73f07dffdc45aced02b686a65043d1f1621e/Formula/j/jq.rb) and [Oniguruma 6.9.10](https://github.com/Homebrew/homebrew-core/blob/fe81358b6d9b5d948df17cbeb60780ffd06586ce/Formula/o/oniguruma.rb). Registry retention is outside this repository's control. The [formula API](https://formulae.brew.sh/docs/api/) lists the current versions and bottle digests if you want to repeat the study with newer artifacts.

Fetch anonymous, pull-only registry tokens. Check the downloaded bytes against the recorded digests before reading the selected archive members. The commands in this section do not run formula code or bottle executables.

```bash
fetch_bottle() {
  local name=$1 digest=$2 output=${3:-$1} token
  token=$(curl -fsSG https://ghcr.io/token --data-urlencode service=ghcr.io \
    --data-urlencode "scope=repository:homebrew/core/$name:pull" |
    nu --stdin -c '$in | from json | get token')
  curl -fsSL --proto '=https' --header "Authorization: Bearer $token" \
    "https://ghcr.io/v2/homebrew/core/$name/blobs/sha256:$digest" \
    -o "$output.tar.gz"
  printf '%s  %s.tar.gz\n' "$digest" "$output" | sha256sum --check
}
fetch_bottle hello 78566829e680af4ececbe5b3aa596c06f9bd0c7b83172a50c4347510a0d8cf0a
fetch_bottle jq ef70e236f58a8a781436ee400f9bdf847ad7d12e75115871fb6a94b9214a1a41
fetch_bottle oniguruma 7d6ab71fff646664b91e8ff91744696ec775357787dbc1a28e45d52759662e8d
tar -xOzf hello.tar.gz hello/2.12.3/bin/hello > brew-hello
tar -xOzf jq.tar.gz jq/1.8.2/bin/jq > brew-jq
tar -xOzf jq.tar.gz jq/1.8.2/lib/libjq.1.dylib > brew-libjq
tar -xOzf oniguruma.tar.gz oniguruma/6.9.10/lib/libonig.5.dylib > brew-onig
llvm-otool -L brew-hello brew-jq brew-libjq brew-onig
llvm-otool -l brew-hello brew-onig | grep -E 'platform|minos|sdk'
```

### Check the consumer's imports

The two jq builds differ in version. Use the Nix jq executable **and** its matching Nix library as consumers in both comparisons. Both candidate Oniguruma providers are version 6.9.10. This test compares symbol names from these specific two-level Mach-O symbol tables and export tries. Re-exports, weak imports and stripped images need more analysis in a general resolver.

```bash
llvm-nm -mu "$jq_bin" "$jq_lib" | tee imports | awk '/from libonig/ { print $3 }' |
  sort -u > required
grep -E ':$|from libonig' imports
export_names() {
  llvm-objdump --macho --exports-trie "$1" |
    awk '/^0x/ { print $2 }' | sort -u
}
export_names "$onig" > nix.exports
export_names brew-onig > brew.exports
wc -l required nix.exports brew.exports
comm -23 required nix.exports
comm -23 required brew.exports
comm -23 nix.exports brew.exports
```

Expected counts are 10, 327 and 319. Both checks for unsatisfied imports should be empty. The last comparison should list eight `_onig_posix_` names. Inspect the [Nix build option](https://github.com/NixOS/nixpkgs/blob/fdc7b8f7b30fdbedec91b71ed82f36e1637483ed/pkgs/by-name/on/oniguruma/package.nix#L24) to see why this difference is plausible.

## Try two structural rewrites

This experiment uses [LLVM's install-name editor](https://llvm.org/docs/CommandGuide/llvm-install-name-tool.html) on copies. It tries the system iconv install name observed in the Hello bottle. For jq it keeps both original Nix libraries private and uses relative search paths. The Homebrew bottles serve only as comparison data.

```bash
mkdir -p stage/bin stage/lib
install -m 755 "$mac" stage/bin/hello
install -m 755 "$jq_bin" stage/bin/jq
install -m 755 "$jq_lib" stage/lib/libjq.1.dylib
install -m 755 "$onig" stage/lib/libonig.5.dylib
iconv=$(llvm-otool -L "$mac" | awk '$1 ~ /libiconv[.]2[.]dylib$/ {print $1}')
test -n "$iconv"
llvm-install-name-tool -change "$iconv" /usr/lib/libiconv.2.dylib stage/bin/hello
llvm-install-name-tool -change "$jq_lib" '@rpath/libjq.1.dylib' \
  -change "$onig" '@rpath/libonig.5.dylib' \
  -add_rpath '@loader_path/../lib' stage/bin/jq
llvm-install-name-tool -id '@rpath/libjq.1.dylib' \
  -change "$onig" '@rpath/libonig.5.dylib' \
  -add_rpath '@loader_path' stage/lib/libjq.1.dylib
llvm-install-name-tool -id '@rpath/libonig.5.dylib' stage/lib/libonig.5.dylib
llvm-otool -L stage/bin/* stage/lib/* | tee linkage
llvm-otool -l stage/bin/* stage/lib/* > loads
grep -E 'LC_RPATH|path @|minos ' loads
if grep -F /nix/store/ loads; then echo "Unresolved load command" >&2; exit 1; fi
strings -a stage/bin/jq | grep -F /nix/store/
```

In the tested sample the load commands were clear, and the last command found a configure-options string. Review such findings separately from loader dependencies. This experiment cannot establish that macOS accepts the signature, that dyld chooses the expected libraries or that the program works on a Mac. See the [native acceptance tests](retargeting.md#what-a-mac-must-verify) before considering distribution.

## Convert Homebrew Linux bottles

Use the `fetch_bottle` function above with the Linux checksums from the same [Hello formula](https://github.com/Homebrew/homebrew-core/blob/fe81358b6d9b5d948df17cbeb60780ffd06586ce/Formula/h/hello.rb). Select just `bin/` and `share/` from each bottle. We supply metadata explicitly because the converter sees an ordinary directory. These temporary packages are for testing only. They omit the upstream license, receipt and other top-level files.

```bash
fetch_bottle hello ab40f4006173c63e0d138bdd2b6634ee467f4685c2b130a3edaa712bfee0809a x86_64
fetch_bottle hello 0557a40320fc342b63c4ebca125d81b8dc782576d619800506e00c4d6dffdf68 arm64
for cpu in x86_64 arm64; do
  mkdir -p "$cpu/keg"
  tar -xzf "$cpu.tar.gz" -C "$cpu/keg" --strip-components=2 --no-same-owner \
    hello/2.12.3/bin hello/2.12.3/share
  "$UNPATCHELF" analyze "$cpu/keg/bin/hello"
  readelf -Wd "$cpu/keg/bin/hello" | grep -E 'NEEDED|PATH'
  "$UNPATCHELF" package "$cpu/keg" -t bookworm --name hello --version 2.12.3 \
    --description 'GNU Hello from a Homebrew Linux bottle' --mirror "$TEST_MIRROR" \
    -o "$cpu.deb"
  dpkg-deb -f "$cpu.deb" Architecture Depends
  dpkg-deb -x "$cpu.deb" "$cpu/root"
  patchelf --print-interpreter "$cpu/root/usr/bin/hello"
  readelf -Wd "$cpu/root/usr/bin/hello" | grep -E 'NEEDED|PATH'
  strings -a "$cpu/root/usr/bin/hello" | grep -F /home/linuxbrew
done
```

Expect a placeholder interpreter of `@@HOMEBREW_PREFIX@@/lib/ld.so` before conversion, an architecture-specific Debian loader afterward and `libc6 (>= 2.34)` on both architectures. The binary still contains its Homebrew locale path.

### Optional Bookworm test

Install the Homebrew-derived amd64 package and run the test from the formula. Here the store-specific fix does not apply, so repeat the old diagnostic by exposing the catalog at the original Homebrew directory. The expected sequence is the English greeting, `brew`, version 2.12.3, English again and then French.

```bash
podman run --rm --network=none -v "$work/x86_64.deb:/tmp/hello.deb:ro" \
  docker.io/library/debian:bookworm-slim sh -eu -c '
    test ! -e /nix/store
    test ! -e /home/linuxbrew
    test ! -e /usr/bin/hello
    dpkg --path-include="/usr/share/locale/*" -i /tmp/hello.deb
    test -s /usr/share/locale/fr/LC_MESSAGES/hello.mo
    export LC_ALL=C
    /usr/bin/hello
    /usr/bin/hello --greeting=brew
    /usr/bin/hello --version | head -1
    export LANGUAGE=fr LC_ALL=C.UTF-8
    /usr/bin/hello
    mkdir -p /home/linuxbrew/.linuxbrew/Cellar/hello/2.12.3/share
    ln -s /usr/share/locale /home/linuxbrew/.linuxbrew/Cellar/hello/2.12.3/share/locale
    /usr/bin/hello'
```

## Optional arm64 execution under QEMU

This step uses the two **Linux** arm64 archives built above. It needs Podman and may compile the [QEMU user-mode emulator](https://www.qemu.org/docs/master/user/main.html) on the first build. We pin the arm64 image by digest from the `debian:bookworm-slim` manifest. No host binfmt registration, privileged container, macOS image or full virtual machine is needed. See [what we actually emulated](retargeting.md#what-we-actually-emulated).

There are two loaders here. The x86_64 loader and libraries in `/emulator` run QEMU. The arm64 loader and libraries inside Debian run the extracted Hello executable. We ask the trusted host loader to list QEMU's own libraries so we can copy them into a small directory without mounting the Nix store. The guest application has no access to the original output.

```bash
nix build "$project#lab-qemu" --out-link "$work/qemu"
qemu="$work/qemu/bin/qemu-aarch64"
"$qemu" --version
dpkg-deb -x "$(basename "$arm").deb" root-arm
host="$work/host-tools"
mkdir -p "$host"
loader=$(patchelf --print-interpreter "$qemu")
cp -L "$qemu" "$loader" "$host/"
"$loader" --list "$qemu" | awk '$2 == "=>" && $3 ~ /^\// {print $3}' |
  while read -r lib; do cp -L "$lib" "$host/"; done
arm_image=docker.io/library/debian@sha256:898b9f95fe67a02cfcc6bf94ad4876c4294e434edc9052e858cb430c2af40ec5
run_emulated() {
  local binary=$1
  local catalogs
  catalogs=$(dirname "$(dirname "$binary")")/share/locale
  shift
  podman run --rm --arch arm64 --network=none \
    -v "$host:/emulator:ro" -v "$binary:/usr/bin/hello:ro" \
    -v "$catalogs:/usr/share/locale:ro" \
    --entrypoint /emulator/ld-linux-x86-64.so.2 "$arm_image" \
    --library-path /emulator /emulator/qemu-aarch64 -L / "$@"
}
for binary in "$work/root-arm/usr/bin/hello" "$work/arm64/root/usr/bin/hello"; do
  run_emulated "$binary" /usr/bin/test '!' -e /nix/store
  run_emulated "$binary" /usr/bin/test '!' -e /home/linuxbrew
  run_emulated "$binary" /lib/ld-linux-aarch64.so.1 --list /usr/bin/hello
  run_emulated "$binary" /usr/bin/hello
  run_emulated "$binary" /usr/bin/hello --greeting=brew
  run_emulated "$binary" /usr/bin/hello --version | head -1
done
for lang in fr de ko; do
  run_emulated "$work/root-arm/usr/bin/hello" -E LC_ALL=C.UTF-8 -E LANGUAGE="$lang" /usr/bin/hello
done
```

Both executables should use Debian's arm64 `libc.so.6`, print `Hello, world!` and `brew`, then identify themselves as GNU Hello 2.12.3. The Nix-derived package should also print all three greetings from the [locale test](#optional-locale-control). This checks dynamic loading and execution of the extracted binaries under emulation. It skips `dpkg` installation and cannot certify native ARM execution. Use the [integration app](testing.md#live-and-debian-tests) on an AArch64 machine for that test.

Return to the checkout and exit the development shell when finished. The lab writes only to the temporary directory printed during setup and to the normal Nix and Podman caches.
