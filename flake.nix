{
  description = "unpatchelf - convert Nix executables and runtime libraries to Debian packages";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      # Mach-O inspection and packaging run on Linux or Darwin.
      # The Debian CLI and its fixtures remain Linux-only.
      withHomebrew =
        key: linuxOutputs:
        nixpkgs.lib.genAttrs
          (
            systems
            ++ [
              "aarch64-darwin"
              "x86_64-darwin"
            ]
          )
          (
            system:
            let
              example = import ./nix/homebrew.nix {
                inherit nixpkgs;
                pkgs = nixpkgs.legacyPackages.${system};
              };
            in
            (linuxOutputs.${system} or { }) // example.${key}
          );
      perSystem =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          debianSystem = nixpkgs.lib.optionalAttrs (system == "x86_64-linux") (
            import ./debian { inherit pkgs; }
          );
          runtime = with pkgs; [
            nushell
            nix
            binutils
            patchelf
            dpkg
            diffutils # dpkg-gensymbols reports removed exports via diff
            gnutar
            coreutils
            findutils
            gnugrep
            gawk
            gzip
            curl
          ];
          cli = pkgs.writeShellApplication {
            name = "unpatchelf";
            runtimeInputs = runtime;
            text = ''
              export LC_ALL=C
              export SSL_CERT_FILE="''${SSL_CERT_FILE:-${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt}"
              # Nushell's generated top-level help can duplicate or omit subcommands.
              if [[ $# == 1 && ( $1 == --help || $1 == -h ) ]]; then set --; fi
              exec nu --no-config-file ${./src}/unpatchelf.nu "$@"
            '';
            meta = {
              description = "Convert Nix executables and runtime libraries to Debian packages";
              license = nixpkgs.lib.licenses.mit;
            };
          };
          fixtures =
            pkgs.runCommand "bookworm-fixtures"
              {
                nativeBuildInputs = [ pkgs.gzip ];
              }
              ''
                main="$out/dists/bookworm/main"
                for arch in amd64 arm64; do
                  mkdir -p "$main/binary-$arch"
                  tuple=x86_64-linux-gnu
                  loader=ld-linux-x86-64.so.2
                  if [ "$arch" = arm64 ]; then
                    tuple=aarch64-linux-gnu
                    loader=ld-linux-aarch64.so.1
                  fi
                  sed -e "s/x86_64-linux-gnu/$tuple/g" -e "s/ld-linux-x86-64[.]so[.]2/$loader/g" \
                    ${./tests/fixtures/contents_sample.txt} |
                    gzip -n > "$main/Contents-$arch.gz"
                  sed "s/amd64/$arch/g" ${./tests/fixtures/packages_sample.txt} |
                    gzip -n > "$main/binary-$arch/Packages.gz"
                done
              '';
          libraryInputs = import ./tests/debian-fixtures.nix { inherit pkgs; };
          testEnv = libraryInputs // {
            HELLO = pkgs.hello;
            ONIG_VERSION = pkgs.oniguruma.version;
            TEST_MIRROR = "file://${fixtures}";
            UNPATCHELF = "${cli}/bin/unpatchelf";
          };
          # Give offline packages and tests the same local closure database.
          offlineSetup = ''
            export HOME="$TMPDIR/home"
            export XDG_CACHE_HOME="$HOME/.cache"
            mkdir -p "$HOME"
            export NIX_REMOTE=local NIX_STATE_DIR="$TMPDIR/state"
            nix-store --load-db < ${
              pkgs.closureInfo {
                rootPaths = [ pkgs.hello ] ++ builtins.attrValues libraryInputs;
              }
            }/registration
          '';
          demo =
            pkgs.runCommand "unpatchelf-debian-demo"
              (
                testEnv
                // {
                  nativeBuildInputs = [ pkgs.nix ];
                  SOURCE_DATE_EPOCH = "1700000000";
                  allowedReferences = [ ];
                }
              )
              ''
                ${offlineSetup}
                mkdir "$out"
                opts=(-t bookworm --mirror "$TEST_MIRROR")
                "$UNPATCHELF" package "$HELLO" "''${opts[@]}" -o "$out/hello.deb"
                "$UNPATCHELF" package "$LIBRARY_V1" --library "''${opts[@]}" -o "$out/library.deb"
                "$UNPATCHELF" package "$LIBRARY_V2" --library "''${opts[@]}" \
                  --previous "$out/library.deb" -o "$out/upgrade.deb"
                "$UNPATCHELF" package "$LIBRARY_CLIENT" --provider "$out/library.deb" \
                  "''${opts[@]}" -o "$out/client.deb"
              '';
          verify =
            mode:
            pkgs.writeShellApplication {
              name = "verify-${mode}";
              meta.description = "Check Debian executables, libraries and consumers (${mode})";
              runtimeInputs = [
                cli
                pkgs.coreutils
                pkgs.diffutils
                pkgs.dpkg
                pkgs.gnugrep
              ];
              runtimeEnv = testEnv // {
                MODE = mode;
                DEBIAN_DEMO = demo;
              };
              text = ''
                ${nixpkgs.lib.optionalString (mode != "mirror") ''export PATH="$PATH:${pkgs.podman}/bin"''}
                ${builtins.readFile ./tests/verify.sh}
                ${builtins.readFile ./tests/verify-libraries.sh}
              '';
            };
          app = drv: {
            type = "app";
            program = nixpkgs.lib.getExe drv;
            inherit (drv) meta;
          };
        in
        {
          packages = {
            default = cli;
            inherit (pkgs) hello;
            inherit fixtures;
            debian-demo = demo;
          }
          // (debianSystem.packages or { })
          // nixpkgs.lib.optionalAttrs (system == "x86_64-linux") {
            # Optional cross-platform samples for docs/retargeting-lab.md.
            # Keep the foreign outputs and emulator out of the CLI and offline checks.
            lab-samples =
              let
                darwin = nixpkgs.legacyPackages.aarch64-darwin;
              in
              pkgs.linkFarm "unpatchelf-lab" {
                llvm = pkgs.llvmPackages.llvm.out;
                linuxArm = nixpkgs.legacyPackages.aarch64-linux.hello;
                macArm = darwin.hello;
                jqBin = darwin.jq.bin;
                jqLib = darwin.jq.out;
                onig = darwin.oniguruma.lib;
              };
            lab-qemu = pkgs.qemu-user.override { hostCpuTargets = [ "aarch64-linux-user" ]; };
          };
          apps = (debianSystem.apps or { }) // {
            default = app cli;
            mirror = app (verify "mirror");
            debian = app (verify "debian");
            integration = app (verify "integration");
          };
          devShells = (debianSystem.devShells or { }) // {
            default = pkgs.mkShell (
              testEnv
              // {
                packages =
                  runtime
                  ++ (with pkgs; [
                    overmind
                    tmux
                    shellcheck
                    nixfmt
                  ]);
              }
            );
          };
          checks = (debianSystem.checks or { }) // {
            package = cli;
            debian-demo = demo;
            tests =
              pkgs.runCommand "unpatchelf-tests"
                (
                  testEnv
                  // {
                    nativeBuildInputs = runtime ++ [ pkgs.stdenv.cc ];
                  }
                )
                ''
                  ${offlineSetup}
                  cp -r ${./src} src
                  cp -r ${./tests} tests
                  for file in tests/test_*.nu; do
                    echo "Running $file"
                    nu --no-config-file "$file"
                  done
                  touch "$out"
                '';
          };
        };
      forAll = key: nixpkgs.lib.genAttrs systems (system: (perSystem system).${key});
    in
    {
      lib.mkDebianGeneration =
        (import ./debian {
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
        }).mkGeneration;
      lib.mkHomebrewCask = import ./nix/mk-homebrew-cask.nix;
      packages = withHomebrew "packages" (forAll "packages");
      apps = withHomebrew "apps" (forAll "apps");
      devShells = withHomebrew "devShells" (forAll "devShells");
      checks = withHomebrew "checks" (forAll "checks");
    };
}
