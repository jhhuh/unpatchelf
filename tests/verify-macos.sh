#!/bin/bash
# Run with macOS Bash and Apple's command-line tools after installing the cask.
# This test does not install, remove, download or re-sign anything.
set -euo pipefail
if [[ $(uname -s) != Darwin || $# == 0 ]]; then
  echo "On a Mac, run: bash tests/verify-macos.sh nix-zstd [nix-gojq]" >&2
  exit 2
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/unpatchelf.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
export HOMEBREW_NO_AUTO_UPDATE=1
sw_vers
uname -m
brew --version
prefix=$(brew --prefix)

check_image() {
  local image=$1
  test -f "$image"
  test ! -L "$image"
  lipo -archs "$image"
  lipo "$image" -verify_arch arm64 x86_64
  otool -arch all -L "$image"
  codesign --verify --strict --all-architectures --verbose=2 "$image"
}

for token in "$@"; do
  case "$token" in
    nix-zstd|nix-gojq) ;;
    *) echo "Unknown cask $token" >&2; exit 2 ;;
  esac
  tool="$prefix/bin/$token"
  room=$(brew --caskroom "$token")
  root=
  for version in "$room"/*; do
    if [[ "$tool" -ef "$version/bin/${token#nix-}" ]]; then root=$version; break; fi
  done
  if [[ -z $root || ! -L $tool || ! -x $tool ]]; then
    echo "Expected $tool to link to an executable in $room" >&2
    exit 1
  fi
  check_image "$root/bin/${token#nix-}"
  "$tool" --version
  if [[ $token == nix-gojq ]]; then
    printf '%s\n' '{"values":["hello","world"]}' | "$tool" -er '.values[1]' | grep -Fx world
  else
    library="$root/lib/libzstd.1.dylib"
    check_image "$library"
    printf 'A compression round trip through the installed command.\n' > input
    if ! DYLD_PRINT_LIBRARIES=1 "$tool" -q -c input > output.zst 2> trace; then
      cat trace >&2
      exit 1
    fi
    "$tool" -q -d -c output.zst | cmp input -
    # Match the actual file, even if dyld prints a path with bin/../lib/.
    loaded=false
    while IFS= read -r line; do
      if [[ $line == */libzstd.1.dylib && "/${line#*/}" -ef "$library" ]]; then
        printf '%s\n' "$line"
        loaded=true
      fi
    done < trace
    if [[ $loaded != true ]]; then
      echo "Could not confirm that dyld loaded $library" >&2
      grep -F libzstd trace >&2 || true
      exit 1
    fi
  fi
  echo "$token passed native checks"
done
