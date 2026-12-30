# Assemble a local Homebrew tap from a pair of trusted, thin Mach-O executables.
# The caller supplies a build-host package set. No Darwin tools run on Linux.
{
  pkgs,
  token,
  binary,
  version,
  name,
  description,
  homepage,
  minimumMacOS,
  inputs,
  privateLibraries ? [ ],
  licenses,
}:
let
  inherit (pkgs) lib;
  matches = regex: value: builtins.isString value && builtins.match regex value != null;
  safeName = matches "[a-zA-Z0-9][a-zA-Z0-9._+-]*";
  platforms = {
    "12" = "monterey";
    "13" = "ventura";
    "14" = "sonoma";
    "15" = "sequoia";
    "26" = "tahoe";
  };
  floor = platforms.${toString minimumMacOS} or (throw "Unsupported macOS major version");
  filename = "${token}-${version}-macos-universal.tar.gz";
  # Ruby double-quoted strings interpret # even after JSON string escaping.
  ruby = value: lib.replaceStrings [ "#" ] [ "\\#" ] (builtins.toJSON value);
  recipe = pkgs.writeText "${token}.rb.in" ''
    cask "${token}" do
      version "${version}"
      sha256 "@sha256@"

      url "file://#{__dir__}/../artifacts/${token}-#{version}-macos-universal.tar.gz"
      name ${ruby name}
      desc ${ruby description}
      homepage ${ruby homepage}

      depends_on macos: :${floor}

      binary "bin/${binary}", target: "${token}"
    end
  '';
  config = pkgs.writeText "${token}-inputs.json" (
    builtins.toJSON {
      inherit
        binary
        inputs
        privateLibraries
        minimumMacOS
        ;
    }
  );

  licenseSource = lib.escapeShellArg "${licenses}";
  macosPackage =
    pkgs.runCommand "${binary}-${version}-macos-universal"
      {
        nativeBuildInputs = with pkgs; [
          nushell
          llvmPackages.llvm.out
          rcodesign
          coreutils
          findutils
          gnugrep
        ];
        allowedReferences = [ ];
      }
      ''
        set -euo pipefail
        export LC_ALL=C
        nu --no-config-file ${./relocate-macho.nu} ${config} "$out"
        mkdir -p "$out/licenses"
        if test -d ${licenseSource}; then
          cp -R ${licenseSource}/. "$out/licenses/"
        else
          cp ${licenseSource} "$out/licenses/LICENSE"
        fi
        if test -z "$(find "$out/licenses" -type f -size +0c -print -quit)" ||
           test -n "$(find "$out/licenses" ! -type f ! -type d -print -quit)"; then
          echo "Supply nonempty license text or a tree of regular notice files" >&2
          exit 1
        fi
        if grep -arFl /nix/store/ "$out"; then
          echo "Unresolved Nix store reference after Mach-O relocation" >&2
          exit 1
        else
          test "$?" -eq 1
        fi
      '';
in
assert lib.assertMsg (
  matches "[a-z0-9][a-z0-9-]*" token && safeName binary && safeName version
) "Use a lowercase cask token and simple binary and version names";
assert lib.assertMsg (lib.all (s: builtins.isString s && s != "") [
  name
  description
  homepage
]) "Casks require a name, description and homepage";
assert lib.assertMsg (
  builtins.isInt minimumMacOS
  &&
    builtins.attrNames inputs == [
      "arm64"
      "x86_64"
    ]
) "Specify a macOS major version and exactly two thin inputs (arm64, x86_64)";
assert lib.assertMsg (
  lib.all (n: safeName n && lib.hasSuffix ".dylib" n) privateLibraries
  && lib.length (lib.unique (map lib.toLower privateLibraries)) == lib.length privateLibraries
) "Private libraries must be unique .dylib basenames";
pkgs.runCommand "${token}-${version}-homebrew"
  {
    nativeBuildInputs = with pkgs; [
      gnutar
      gzip
      coreutils
      gnused
    ];
    allowedReferences = [ ];
    passthru = {
      inherit
        macosPackage
        token
        binary
        version
        filename
        ;
    };
  }
  ''
    set -euo pipefail
    mkdir -p "$out/tap/Casks" "$out/tap/artifacts"
    pack() {
      tar --sort=name --format=ustar --mtime=@1 --owner=0 --group=0 \
        --numeric-owner --mode='u+rwX,go+rX,go-w' -cf - "$@" | gzip -n -9
    }
    payload="$out/tap/artifacts/${filename}"
    files=(bin licenses)
    if test -d ${macosPackage}/lib; then files+=(lib); fi
    pack -C ${macosPackage} "''${files[@]}" > "$payload"
    digest=$(sha256sum "$payload" | cut -d ' ' -f 1)
    sed "s/^  sha256 \"@sha256@\"/  sha256 \"$digest\"/" \
      ${recipe} > "$out/tap/Casks/${token}.rb"
    pack -C "$out/tap" Casks artifacts > "$out/${token}-homebrew.tar.gz"
  ''
