# Trust the pinned keyring, check the signed indexes when regenerating the
# lock, and use per-file fixed-output derivations for ordinary builds.
{ pkgs }:
let
  inherit (pkgs) lib;
  mirror = "https://deb.debian.org/debian";
  snapshot = "https://snapshot.debian.org/archive/debian/20261122T120000Z";
  download =
    pair:
    let
      file = builtins.head pair;
      urls = map (base: "${base}/${file}") (
        if lib.hasPrefix "pool/" file then
          [
            mirror
            snapshot
          ]
        else
          [
            snapshot
            mirror
          ]
      );
    in
    pkgs.fetchurl {
      inherit urls;
      name = lib.strings.sanitizeDerivationName (builtins.baseNameOf file);
      sha256 = builtins.elemAt pair 1;
    };
  keyring = download [
    "pool/main/d/debian-archive-keyring/debian-archive-keyring_2025.1_all.deb"
    "9ea7778e443144ca490668737a8ab22dd3e748bb99e805e22ec055abeb3c7fac"
  ];
  release = download [
    "dists/trixie/InRelease"
    "bfacad4ca61899ce20d4a0d439f29339f66541561b67506364efb88e27dee870"
  ];
  binaries = download [
    "dists/trixie/main/binary-amd64/Packages.xz"
    "be3d7d96a040eda0505c1808cccc67f183bbc05dff0842c50f88e6c396557412"
  ];
  sources = download [
    "dists/trixie/main/source/Sources.xz"
    "b449439c113900c8607c1005f7a1ec0704d0f3b7376ba312b2150c79e4e4e06c"
  ];
  lock = builtins.fromJSON (builtins.readFile ./trixie-amd64.json);
  packages = lib.mapAttrs (_: download) lock.archives;
  select = names: lib.genAttrs names (name: packages.${name});
  farm =
    name: set: pkgs.linkFarm name (lib.mapAttrs' (n: path: lib.nameValuePair "${n}.deb" path) set);
in
{
  inherit packages;
  runtime = select lock.runtime;
  kernel = packages.${lib.findSingle (lib.hasPrefix "linux-image-") null null lock.boot};
  busybox = packages.busybox-static;
  source = pkgs.linkFarm "debian-openssh-source" (lib.mapAttrs (_: download) lock.sources);
  build = farm "trixie-openssh-build-inputs" (select lock.build);
  archives = farm "trixie-runtime-archives" (select (lock.runtime ++ lock.boot));
  resolve =
    pkgs.runCommand "trixie-amd64.json"
      {
        nativeBuildInputs = with pkgs; [
          python3
          dpkg
          gnupg
          apt
        ];
      }
      ''
        dpkg-deb -x ${keyring} keys
        python3 ${./lock.py} "$PWD/keys/usr/share/keyrings/debian-archive-keyring.pgp" \
          ${release} ${binaries} ${sources} > "$out"
      '';
}
