# Continue tests/verify.sh with the same mirror, cache and temporary workspace.
opts=(-t bookworm --mirror "$mirror")
mkdir libraries
cd libraries || exit 1
"$UNPATCHELF" package "$LIBRARY_V1" --library "${opts[@]}" -o library.deb
"$UNPATCHELF" package "$LIBRARY_V2" --library "${opts[@]}" --previous library.deb -o upgrade.deb
"$UNPATCHELF" package "$LIBRARY_CLIENT" --provider library.deb "${opts[@]}" -o client.deb
for file in library.deb upgrade.deb client.deb; do
  cmp "$file" "$DEBIAN_DEMO/$file"
done
dpkg-deb -f client.deb Depends | grep -F 'libuphello1 (>= 1.0)'
dpkg-deb -I upgrade.deb symbols | grep -Fx ' uphello_message@Base 1.0'
dpkg-deb -I upgrade.deb symbols | grep -Fx ' uphello_revision@Base 1.1'

# A directory package can provide its own library, even if its original
# lib/ directory omitted the link used by the dynamic loader.
bundle=../bundled-uphello-1.0
mkdir -p "$bundle/bin" "$bundle/lib"
cp "$LIBRARY_CLIENT/bin/uphello" "$bundle/bin/"
cp "$LIBRARY_V1/lib/libuphello.so.1.0" "$bundle/lib/"
"$UNPATCHELF" package "$bundle" "${opts[@]}" -o bundled.deb
dpkg-deb -f bundled.deb Depends | grep -Fx 'libc6 (>= 2.34)'

# Exercise a real Nix library whose development metadata contains store paths.
"$UNPATCHELF" package "$ONIG_LIBRARY" --library --version "$ONIG_VERSION-1" "${opts[@]}" -o onig.deb
"$UNPATCHELF" package "$ONIG_CLIENT" --provider onig.deb "${opts[@]}" -o onig-client.deb
dpkg-deb -f onig-client.deb Depends | grep -F "libonig5 (>= $ONIG_VERSION-1)"
if [[ $MODE != mirror ]]; then
  podman run --rm --network=none -v "$PWD:/packages:ro" -e ONIG_VERSION \
    docker.io/library/debian:bookworm-slim sh -eu -c '
      test ! -e /nix/store
      if dpkg-query -W libuphello1 >/dev/null 2>&1 ||
         dpkg-query -W libonig5 >/dev/null 2>&1; then
        echo "Expected a clean image without the test libraries" >&2
        exit 1
      fi
      cd /packages
      dpkg -i bundled.deb
      test "$(/usr/bin/uphello)" = "Hello from libuphello 1.0"
      dpkg -r bundled-uphello
      if dpkg -i client.deb > /tmp/first-install 2>&1; then
        echo "Client configured without its library" >&2
        exit 1
      fi
      grep -F "libuphello1" /tmp/first-install
      dpkg -i library.deb client.deb onig.deb onig-client.deb
      ldconfig -p | grep -F libuphello.so.1
      ldconfig -p | grep -F libonig.so.5
      test "$(/usr/bin/onig-version)" = "$ONIG_VERSION"
      test "$(/usr/bin/uphello)" = "Hello from libuphello 1.0"
      sha256sum /usr/bin/uphello > /tmp/client.sha256
      dpkg -i upgrade.deb
      sha256sum -c /tmp/client.sha256
      test "$(/usr/bin/uphello)" = "Hello from libuphello 1.1"
      test ! -e /nix/store
      dpkg -r uphello libuphello1 onig-version libonig5
      test ! -e /usr/bin/uphello
      if ldconfig -p | grep -F libuphello.so.1; then exit 1; fi
    '
fi
echo "Passed $MODE (runtime libraries and consumers)"
