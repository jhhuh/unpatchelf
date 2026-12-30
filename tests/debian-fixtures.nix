# Two genuine, ABI-compatible releases of a tiny public library. The
# program remains linked to the first output throughout the upgrade test.
{ pkgs }:
let
  library =
    version:
    pkgs.runCommandCC "libuphello-${version}" { } ''
      mkdir -p "$out"/{include,lib}
      cd "$out/lib"
      "$CC" -O2 -fPIC -shared -Wl,-soname,libuphello.so.1 \
        -o libuphello.so.${version} -x c - <<'C'
      const char *uphello_message(void) { return "Hello from libuphello ${version}"; }
      ${pkgs.lib.optionalString (version != "1.0") "int uphello_revision(void) { return 1; }"}
      C
      ln -s libuphello.so.${version} libuphello.so.1
      ln -s libuphello.so.1 libuphello.so
      printf 'prefix=%s\n' "$out" > libuphello.la
      echo 'const char *uphello_message(void);' > "$out/include/uphello.h"
    '';
  client =
    name: dep: lib: function:
    pkgs.runCommandCC "${name}-1.0" { } ''
      mkdir -p "$out/bin"
      "$CC" -O2 -o "$out/bin/${name}" -L${dep}/lib -x c - -l${lib} <<'C'
      #include <stdio.h>
      extern const char *${function}(void);
      int main(void) { return puts(${function}()) < 0; }
      C
    '';
  v1 = library "1.0";
in
{
  LIBRARY_V1 = v1;
  LIBRARY_V2 = library "1.1";
  LIBRARY_CLIENT = client "uphello" v1 "uphello" "uphello_message";
  ONIG_LIBRARY = pkgs.oniguruma.lib;
  ONIG_CLIENT = client "onig-version" pkgs.oniguruma.lib "onig" "onig_version";
}
