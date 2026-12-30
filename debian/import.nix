# A single importer for published archives and local Debian source builds.
{ pkgs }:
name: deb:
pkgs.runCommand "trixie-${name}"
  {
    outputs = [
      "out"
      "program"
      "units"
      "defaults"
      "state"
      "control"
    ];
    nativeBuildInputs = [
      pkgs.python3
      pkgs.dpkg
    ];
  }
  ''
    python3 ${./import.py} ${pkgs.lib.escapeShellArg name} ${deb}
  ''
