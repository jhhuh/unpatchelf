# Included by writeShellApplication. Only the initial image pull needs network.
# This digest selects the amd64 Linux image with Homebrew 7.0.24.
image=ghcr.io/homebrew/brew@sha256:c383acad194ada1dbd7e6327183d4b123762806ae53cb03c65642693d38490ff
gojq_hashes=$(cd "$GOJQ_PACKAGE" && sha256sum bin/gojq)
zstd_hashes=$(cd "$ZSTD_PACKAGE" && sha256sum bin/zstd lib/libzstd.1.dylib)
podman run --rm -i --network=none \
  -e HOMEBREW_NO_ANALYTICS=1 -e HOMEBREW_NO_AUTO_UPDATE=1 \
  -e HOMEBREW_NO_INSTALL_FROM_API=1 \
  -e GOJQ_HASHES="$gojq_hashes" -e ZSTD_HASHES="$zstd_hashes" \
  -v "$GOJQ_ARCHIVE:/tmp/nix-gojq-homebrew.tar.gz:ro" \
  -v "$ZSTD_ARCHIVE:/tmp/nix-zstd-homebrew.tar.gz:ro" \
  "$image" bash -eu -s <<'BREW'
set -o pipefail
test ! -e /nix/store
brew --version
HOMEBREW_DEVELOPER=1 brew tap-new --no-git local/unpatchelf
tap=$(brew --repository local/unpatchelf)
for binary in gojq zstd; do
  token="nix-$binary"
  cask="local/unpatchelf/$token"
  tar -xzf "/tmp/$token-homebrew.tar.gz" -C "$tap"
  brew trust --cask "$cask"
  for arch in arm intel; do
    brew fetch --force --cask --os=sonoma --arch="$arch" "$cask"
  done
  HOMEBREW_DEVELOPER=1 brew unpack --cask --destdir=/tmp/unpacked "$cask"
  directories=(/tmp/unpacked/"$token"-*)
  test "${#directories[@]}" -eq 1
  test -x "${directories[0]}/bin/$binary"
  expected=$GOJQ_HASHES
  if [[ $binary == zstd ]]; then expected=$ZSTD_HASHES; fi
  (cd "${directories[0]}" && sha256sum --check <<< "$expected")

  # The cask must never offer Mach-O to Linux. Damage just this cask's copy
  # inside the ephemeral container to check Homebrew's digest enforcement.
  if brew install --cask "$cask" >install.log 2>&1; then
    echo "Unexpectedly accepted $token on Linux" >&2
    exit 1
  fi
  grep -Fq 'This cask requires macOS' install.log || { cat install.log >&2; exit 1; }
  printf 'damaged' >> "$tap"/artifacts/"$token"-*.tar.gz
  if brew fetch --force --cask --os=sonoma --arch=arm "$cask" >fetch.log 2>&1; then
    echo "Unexpectedly accepted the damaged $token payload" >&2
    exit 1
  fi
  grep -Fq 'reports different checksum' fetch.log || { cat fetch.log >&2; exit 1; }
  echo "$token passed Homebrew fetch, unpack, OS restriction and checksum tests"
done
BREW
