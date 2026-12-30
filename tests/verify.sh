# Included by writeShellApplication, which enables errexit, nounset and pipefail.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export XDG_CACHE_HOME="$work/cache" SOURCE_DATE_EPOCH=1700000000
mirror=https://deb.debian.org/debian
if [[ $MODE == debian ]]; then mirror=$TEST_MIRROR; fi
cd "$work" || exit 1
for kind in directory single; do
  input=$HELLO
  metadata=()
  if [[ $kind == single ]]; then
    input=$HELLO/bin/hello
    metadata=(--name hello --version "${HELLO##*-}")
  fi
  "$UNPATCHELF" analyze "$input" -o analysis.json
  "$UNPATCHELF" resolve analysis.json -t bookworm --mirror "$mirror" -o resolved.json
  "$UNPATCHELF" build resolved.json "${metadata[@]}" -o staged.deb
  "$UNPATCHELF" package "$input" -t bookworm --mirror "$mirror" "${metadata[@]}" -o direct.deb
  cmp staged.deb direct.deb
  if [[ $kind == directory ]]; then cmp staged.deb "$DEBIAN_DEMO/hello.deb"; fi
  dpkg-deb --info staged.deb
  dpkg-deb --field staged.deb Depends | grep -Fx 'libc6 (>= 2.34)'
  if [[ $MODE != mirror ]]; then
    podman run --rm --network=none -e KIND="$kind" -v "$work/staged.deb:/tmp/hello.deb:ro" \
      docker.io/library/debian:bookworm-slim sh -eu -c '
        . /etc/os-release
        test "$VERSION_CODENAME" = bookworm
        test ! -e /nix/store
        test ! -e /usr/bin/hello
        # Restore catalogs excluded by the slim image for this install only.
        dpkg --path-include="/usr/share/locale/*" --install /tmp/hello.deb
        test "$(LC_ALL=C /usr/bin/hello)" = "Hello, world!"
        catalog=/usr/share/locale/fr/LC_MESSAGES/hello.mo
        if [ "$KIND" = directory ]; then
          test -s "$catalog"
          test "$(LC_ALL=C.UTF-8 LANGUAGE=fr /usr/bin/hello)" = "Bonjour, le monde !"
          test "$(LC_ALL=C.UTF-8 LANGUAGE=de /usr/bin/hello)" = "Hallo, Welt!"
          test "$(LC_ALL=C.UTF-8 LANGUAGE=ko /usr/bin/hello)" = "안녕하세요, 여러분!"
          echo "Passed French, German and Korean translations"
        else
          test ! -e "$catalog"
          test "$(LC_ALL=C.UTF-8 LANGUAGE=fr /usr/bin/hello)" = "Hello, world!"
        fi
        test ! -e /nix/store
        /usr/bin/hello --version
      '
  fi
  echo "Passed $MODE ($kind)"
done
