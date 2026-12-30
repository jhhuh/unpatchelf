# Enablement and managed files depend on a package set. The imported
# packages don't depend on enablement, system identity or machine state.
{ pkgs }:
{
  label,
  packages,
  activation ? "service",
  verbose ? false,
}:
assert builtins.elem activation [
  "service"
  "socket"
  "disabled"
];
let
  inputs = pkgs.linkFarm "debian-packages-${label}" packages;
  dropin = pkgs.writeText "60-generation.conf" "LogLevel VERBOSE\n";
in
pkgs.runCommand "debian-generation-${label}"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.systemd
    ];
  }
  ''
    mkdir "$out"
    python3 ${./compose.py} ${inputs} ${pkgs.lib.escapeShellArg label} ${activation} \
      "${pkgs.lib.optionalString verbose (toString dropin)}" > "$out/plan.json"
    echo ${activation} > "$out/activation"
  ''
