{ pkgs, nixpkgs }:
let
  inherit (pkgs) go gojq;
  inherit (gojq) version;
  mkHomebrewCask = import ./mk-homebrew-cask.nix;
  tools = with pkgs; [
    coreutils
    gnutar
    gzip
    llvmPackages.llvm.out
    rcodesign
  ];
  shell = pkgs.mkShellNoCC {
    packages = tools ++ [
      go
      pkgs.llvmPackages.lld.out
      pkgs.nushell
      pkgs.ruby
      pkgs.shellcheck
      pkgs.nixfmt
    ];
  };

  # Build two thin executables locally using the build host's Go compiler.
  gojqInputs =
    pkgs.runCommand "gojq-${version}-macos-inputs"
      {
        nativeBuildInputs = with pkgs; [
          go
          findutils
          gnutar
          gzip
          coreutils
        ];
        allowedReferences = [ ];
      }
      ''
        set -euo pipefail
        export GOENV=off GOCACHE="$TMPDIR/go-cache" GOPATH="$TMPDIR/go-path"
        export GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local CGO_ENABLED=0 GOOS=darwin
        cp -R ${gojq.src} source
        chmod u+w source
        cd source
        ln -s ${gojq.goModules} vendor

        # nixpkgs prepends its tzdata store path to Go's time-zone search.
        # Use this compiler release's unpatched file for the target only.
        tar -xzf ${go.src} go/LICENSE go/src/time/zoneinfo_unix.go
        printf '{"Replace":{"%s/src/time/zoneinfo_unix.go":"%s/go/src/time/zoneinfo_unix.go"}}\n' \
          "$(go env GOROOT)" "$PWD" > overlay.json
        mkdir -p "$out/licenses"
        for arch in arm64 amd64; do
          GOARCH="$arch" go build -p "$NIX_BUILD_CORES" -overlay=overlay.json \
            -mod=vendor -trimpath -buildvcs=false -ldflags='-s -w -buildid=' \
            -o "$out/gojq-$arch" ./cmd/gojq
        done

        install -m 0644 LICENSE "$out/licenses/gojq-LICENSE"
        install -m 0644 go/LICENSE "$out/licenses/go-LICENSE"
        cd vendor
        find . -type f \( -name LICENSE -o -name NOTICE \) -print0 |
          while IFS= read -r -d "" notice; do
            install -Dm0644 "$notice" "$out/licenses/$notice"
          done
      '';

  homebrew = mkHomebrewCask {
    inherit pkgs version;
    token = "nix-gojq";
    name = "gojq";
    description = "Pure Go jq implementation built with Nix";
    homepage = "https://github.com/itchyny/gojq";
    binary = "gojq";
    minimumMacOS = 12;
    inputs = {
      arm64 = "${gojqInputs}/gojq-arm64";
      x86_64 = "${gojqInputs}/gojq-amd64";
    };
    licenses = "${gojqInputs}/licenses";
  };
  macos-gojq = homebrew.macosPackage;

  # Repackage existing Nix Darwin outputs, including their shared library.
  # Keep these foreign inputs out of the default, offline flake checks.
  zstd = mkHomebrewCask {
    inherit pkgs;
    inherit (pkgs.zstd) version;
    token = "nix-zstd";
    name = "Zstandard";
    description = "Zstandard compression tool with a private copy of libzstd";
    homepage = "https://facebook.github.io/zstd/";
    binary = "zstd";
    minimumMacOS = 14;
    inputs = {
      arm64 = "${nixpkgs.legacyPackages.aarch64-darwin.zstd.bin}/bin/zstd";
      x86_64 = "${nixpkgs.legacyPackages.x86_64-darwin.zstd.bin}/bin/zstd";
    };
    privateLibraries = [ "libzstd.1.dylib" ];
    licenses = "${pkgs.zstd.src}/LICENSE";
  };

  check =
    cask:
    pkgs.runCommand "check-${cask.token}-${cask.version}-homebrew"
      {
        nativeBuildInputs = tools ++ [
          pkgs.gawk
          pkgs.gnugrep
          pkgs.diffutils
          pkgs.ruby
        ];
      }
      ''
        bash ${../tests/check-homebrew.sh} ${cask} ${cask.token} ${cask.binary} ${cask.filename} ${cask.macosPackage}
        touch "$out"
      '';

  brewTest = pkgs.writeShellApplication {
    name = "verify-homebrew";
    meta.description = "Let Homebrew fetch and unpack both macOS casks in an isolated Linux container";
    runtimeInputs = [ pkgs.coreutils ];
    runtimeEnv = {
      GOJQ_ARCHIVE = "${homebrew}/nix-gojq-homebrew.tar.gz";
      GOJQ_PACKAGE = macos-gojq;
      ZSTD_ARCHIVE = "${zstd}/nix-zstd-homebrew.tar.gz";
      ZSTD_PACKAGE = zstd.macosPackage;
    };
    text = ''
      export PATH="$PATH:${pkgs.podman}/bin"
      ${builtins.readFile ../tests/verify-homebrew.sh}
    '';
  };
in
{
  packages = {
    inherit homebrew macos-gojq;
    homebrew-zstd = zstd;
    homebrew-zstd-check = check zstd;
    macos-zstd = zstd.macosPackage;
  };
  checks.homebrew = check homebrew;
  checks.macho = import ../tests/macho.nix { inherit pkgs mkHomebrewCask check; };
  devShells = {
    homebrew = shell;
  }
  // pkgs.lib.optionalAttrs pkgs.stdenv.isDarwin { default = shell; };
  apps = pkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
    homebrew-test = {
      type = "app";
      program = pkgs.lib.getExe brewTest;
      inherit (brewTest) meta;
    };
  };
}
