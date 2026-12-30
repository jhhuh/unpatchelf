#!/usr/bin/env bash
# Inspect both archive layers exactly as a Mac receives them.
set -euo pipefail
homebrew=$1
token=$2
binary=$3
filename=$4
package=$5
export LC_ALL=C
mkdir moved payload
tar -xzf "$homebrew/$token-homebrew.tar.gz" -C moved
diff -r "$homebrew/tap" moved

cask="moved/Casks/$token.rb"
archive="moved/artifacts/$filename"
ruby -c "$cask"
hash=$(awk -F '"' '/^  sha256 / {print $2}' "$cask")
printf '%s  %s\n' "$hash" "$archive" | sha256sum --check
tar -xzf "$archive" -C payload
diff -r --exclude=relocation.json "$package" payload
test ! -e payload/relocation.json
test -x "payload/bin/$binary"
if grep -arFl /nix/store/ payload; then
  echo "Nix store reference in the archived payload" >&2
  exit 1
else
  test "$?" -eq 1
fi

check_image() {
  local file=$1 minimum=$2 cpu
  shift 2
  test -x "$file"
  test ! -L "$file"
  llvm-lipo "$file" -verify_arch arm64 x86_64
  printf '%s\n' "$@" > expected
  for cpu in arm64 x86_64; do
    llvm-lipo "$file" -thin "$cpu" -output "$cpu"
    llvm-otool -l "$cpu" > loads
    awk '$1 == "name" {print $2}' loads | diff -u expected -
    if grep -q LC_RPATH loads; then
      echo "Unexpected run path in $file ($cpu)" >&2
      exit 1
    fi
    rcodesign extract macho-target "$cpu" > target
    grep -Fx 'Platform: macOS' target
    grep -Fx "Minimum OS: $minimum" target

    # An ad hoc signature has no publisher certificate. Compare the stored
    # page digests with a fresh computation. Apple policy requires a Mac.
    rcodesign extract code-directory "$cpu" > directory
    grep -q 'ADHOC' directory
    awk '/code_digests: \[/,/\]/ {if ($1 ~ /^[0-9a-f]{64},$/) {sub(/,/, "", $1); print $1}}' \
      directory > stored
    test -s stored
    rcodesign compute-code-hashes "$cpu" | diff -u stored -
    echo "$file ($cpu) has $(wc -l < stored) matching code pages"
  done
}

# Exercise the symlink layout used by Homebrew's binary stanza on Darwin.
mkdir prefix
ln -s "$PWD/payload/bin/$binary" "prefix/$token"
case "$binary" in
  gojq)
    grep -Fx '  depends_on macos: :monterey' "$cask"
    test -s payload/licenses/go-LICENSE
    test -s payload/licenses/gojq-LICENSE
    test -s payload/licenses/github.com/itchyny/go-yaml/NOTICE
    check_image payload/bin/gojq 12.0.0 /usr/lib/dyld /usr/lib/libSystem.B.dylib /usr/lib/libresolv.9.dylib
    if [[ $(uname -s) == Darwin ]]; then
      printf '%s\n' '{"values":["hello","world"]}' | "prefix/$token" -er '.values[1]' | grep -Fx world
    fi
    ;;
  zstd)
    grep -Fx '  depends_on macos: :sonoma' "$cask"
    test -s payload/licenses/LICENSE
    check_image payload/bin/zstd 14.0.0 /usr/lib/dyld '@loader_path/../lib/libzstd.1.dylib' /usr/lib/libSystem.B.dylib
    check_image payload/lib/libzstd.1.dylib 14.0.0 '@rpath/libzstd.1.dylib' /usr/lib/libSystem.B.dylib
    if [[ $(uname -s) == Darwin ]]; then
      printf 'unpatchelf\n' > input
      "prefix/$token" -q -c input | "prefix/$token" -q -d -c | cmp input -
    fi
    ;;
  sample)
    # Synthetic loader graph. The assembly fixture requires no Apple SDK.
    check_image payload/bin/sample 14.0.0 /usr/lib/dyld '@loader_path/../lib/libparent.dylib'
    check_image payload/lib/libparent.dylib 14.0.0 '@rpath/libparent.dylib' '@loader_path/libchild.dylib'
    check_image payload/lib/libchild.dylib 14.0.0 '@rpath/libchild.dylib'
    ;;
  *) echo "Missing expectations for $binary" >&2; exit 1 ;;
esac
