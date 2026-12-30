# Optional Debian system lab. Keep the VM toolchain out of the converter.
{ pkgs }:
let
  archive = import ./archive.nix { inherit pkgs; };
  boot = import ./boot.nix { inherit pkgs archive; };
  task = import ./task.nix { inherit pkgs archive boot; };
  rebuilt = import ./rebuild.nix { inherit archive task; };
  lifecycle = import ./lifecycle.nix { inherit pkgs archive task; };
  importDeb = import ./import.nix { inherit pkgs; };
  runtime = pkgs.lib.mapAttrs importDeb archive.runtime;
  generation = import ./generation.nix { inherit pkgs; };
  image = import ./image.nix { inherit pkgs archive; };
  mkGeneration =
    {
      label ? "local",
      activation ? "service",
      verbose ? false,
      openssh ? "published",
    }:
    assert builtins.elem openssh [
      "published"
      "rebuilt"
    ];
    assert builtins.match "[a-zA-Z0-9][a-zA-Z0-9._+-]*" label != null;
    generation {
      inherit label activation verbose;
      packages =
        runtime
        // pkgs.lib.optionalAttrs (openssh == "rebuilt") {
          openssh-server = importDeb "openssh-server" rebuilt;
        };
    };
  first = mkGeneration { label = "A"; };
  socket = {
    label = "B";
    activation = "socket";
    verbose = true;
  };
  second = mkGeneration (socket // { openssh = "rebuilt"; });
  disabled = mkGeneration {
    label = "disabled";
    activation = "disabled";
  };

  policy =
    pkgs.runCommand "debian-policy-tests"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.dpkg
        ];
      }
      ''
        cp ${./compose.py} compose.py
        cp ${./state.py} state.py
        cp ${./import.py} import.py
        cp ${./test_import.py} test_import.py
        cp ${./test_policy.py} test_policy.py
        python3 -B -m unittest discover
        touch "$out"
      '';
  report =
    pkgs.runCommand "debian-comparison.json"
      {
        nativeBuildInputs = with pkgs; [
          python3
          binutils
          diffutils
        ];
      }
      ''
        cmp ${./trixie-amd64.json} ${archive.resolve}
        test -e ${policy}
        cp ${./state.py} state.py
        cp ${./compare.py} compare.py
        python3 -B compare.py ${first} ${second} ${mkGeneration socket} ${disabled} ${lifecycle} > "$out"
      '';
  system = pkgs.linkFarm "debian-system" {
    inherit boot;
    image-a = image first;
    image-b = image second;
    generation-a = first;
    generation-b = second;
    "comparison.json" = report;
    "lifecycle.json" = lifecycle;
    "trixie-amd64.json" = archive.resolve;
  };
  rollback = pkgs.writeShellApplication {
    name = "debian-rollback";
    runtimeInputs = with pkgs; [
      qemu_kvm
      e2fsprogs
      coreutils
      diffutils
      gnugrep
      gnused
      jq
    ];
    runtimeEnv.DEBIAN_SYSTEM = system;
    text = builtins.readFile ./vm.sh + "\n" + builtins.readFile ./rollback.sh;
    meta.description = "Boot the Debian service, source rebuild and rollback on one private state disk";
  };
in
{
  inherit mkGeneration;
  apps.debian-rollback = {
    type = "app";
    program = pkgs.lib.getExe rollback;
    inherit (rollback) meta;
  };
  checks.debian-policy = policy;
  packages = {
    debian-lifecycle = lifecycle;
    debian-system = system;
    debian-compare = report;
    debian-rollback-check = pkgs.runCommand "debian-rollback-check" { } ''
      set -o pipefail
      ${pkgs.lib.getExe rollback} | tee "$out"
    '';
    debian-generation-a = first;
    debian-generation-b = second;
    debian-image-a = image first;
    debian-image-b = image second;
    debian-rebuilt-ssh = rebuilt;
    debian-boot = boot;
    debian-openssh = runtime.openssh-server;
    debian-runtime = pkgs.linkFarm "trixie-runtime" runtime;
    debian-lock = archive.resolve;
    debian-archives = archive.archives;
    debian-openssh-source = archive.source;
    debian-build-inputs = archive.build;
  };
  devShells.debian-system = pkgs.mkShellNoCC {
    packages = with pkgs; [
      apt
      dash
      dpkg
      gnupg
      python3
      xz
      curl
      gnutar
      gzip
      cpio
      binutils
      coreutils
      diffutils
      findutils
      gnugrep
      gawk
      gnused
      jq
      nix
      nixfmt
      shellcheck
      e2fsprogs
      kmod
      squashfsTools
      qemu_kvm
      systemd
    ];
  };
}
