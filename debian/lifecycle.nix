# A reference dpkg transition in a private guest. Keep old packages out of
# both the declared machine and the source builder.
{
  pkgs,
  archive,
  task,
}:
let
  inherit (pkgs) lib;
  # Debian 13.2, trixie/main/binary-amd64/Packages.xz, verified against
  # signed InRelease a3f869d29c521a824ac8a9d7619b2539532af2d3ce5d5003c25e1df8f497bb23.
  previous =
    lib.mapAttrs
      (
        name: sha256:
        pkgs.fetchurl {
          url = "https://snapshot.debian.org/archive/debian/20251229T000000Z/pool/main/o/openssh/${name}_10.0p1-7_amd64.deb";
          inherit sha256;
        }
      )
      {
        openssh-server = "142c0603ed45653050751415444f0b05abf8a258301237ba22a97612f146bc38";
        openssh-client = "806444bc63f17e6357934bee66a29e7ccd9c5b8a2204dd8c56085b1840e9d668";
        openssh-sftp-server = "35b88a7ac1fc56ab4cb5c80d5e09cb8702a6a730799bff03747b46d4e284462e";
      };
  current = lib.getAttrs (builtins.attrNames previous) archive.runtime;
  archives = packages: lib.mapAttrs' (n: p: lib.nameValuePair "${n}.deb" p) packages;
in
task {
  name = "debian-openssh-lifecycle.json";
  pool = pkgs.linkFarm "debian-reference-root" (
    archives (removeAttrs archive.runtime (builtins.attrNames previous))
  );
  inputs = pkgs.linkFarm "debian-reference-versions" {
    previous = pkgs.linkFarm "openssh-13.2" (archives previous);
    current = pkgs.linkFarm "openssh-13.8" (archives current);
  };
  script = ./lifecycle.sh;
}
