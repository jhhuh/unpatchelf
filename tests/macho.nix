# Exercise transitive load commands without a Darwin builder, SDK, or cache.
{
  pkgs,
  mkHomebrewCask,
  check,
}:
let
  fixture =
    cpu:
    pkgs.runCommand "macho-fixture-${cpu}"
      {
        nativeBuildInputs = with pkgs.llvmPackages; [
          llvm.out
          lld.out
        ];
      }
      ''
        set -euo pipefail
        mkdir -p "$out/lib"
        printf '.text\n.globl _main\n_main:\nret\n' |
          llvm-mc -filetype=obj -triple ${cpu}-apple-macos -o main.o
        ld=(ld64.lld -arch ${cpu} -platform_version macos 14.0 14.4 -headerpad_max_install_names)
        parent="$out/lib/libparent.dylib"
        child="$out/lib/libchild.dylib"
        "''${ld[@]}" -dylib -install_name "$child" -o "$child" main.o
        "''${ld[@]}" -dylib -install_name "$parent" -needed_library "$child" -o "$parent" main.o
        "''${ld[@]}" -needed_library "$parent" -o "$out/sample" main.o
        "''${ld[@]}" -needed_library "$parent" -rpath /tmp -o "$out/rpath" main.o
        ld64.lld -arch ${cpu} -platform_version macos 14.1 14.4 main.o -o "$out/newer"
        if [[ ${cpu} == arm64 ]]; then
          printf '.text\n.globl _main\n_main:\nret\n' |
            llvm-mc -filetype=obj -triple arm64-apple-ios -o ios.o
          ld64.lld -arch arm64 -platform_version ios 14.0 14.4 ios.o -o "$out/ios"
        fi
        # A matching filename is insufficient if the library identifies another provider.
        wrong="$out/lib/libwrong.dylib"
        "''${ld[@]}" -dylib -install_name "$wrong" -o "$wrong" main.o
        "''${ld[@]}" -needed_library "$wrong" -o "$out/mismatch" main.o
        llvm-install-name-tool -id "$child" "$wrong"
        printf '.section __TEXT,__cstring,cstring_literals\n.asciz "/nix/store/leftover/data"\n' |
          llvm-mc -filetype=obj -triple ${cpu}-apple-macos -o data.o
        "''${ld[@]}" -needed_library "$parent" -o "$out/leftover" main.o data.o
        printf 'Test fixture\n' > "$out/LICENSE"
      '';
  arm = fixture "arm64";
  intel = fixture "x86_64";
  args = {
    inherit pkgs;
    token = "nix-sample";
    binary = "sample";
    version = "1.0";
    name = "Sample";
    description = "Fixture with two libraries";
    homepage = "https://example.org/";
    minimumMacOS = 14;
    inputs = {
      arm64 = "${arm}/sample";
      x86_64 = "${intel}/sample";
    };
    privateLibraries = [
      "libparent.dylib"
      "libchild.dylib"
    ];
    licenses = "${arm}/LICENSE";
  };
  sample = mkHomebrewCask args;
  reject =
    message: overrides:
    pkgs.testers.testBuildFailure' {
      # The failure log itself can mention paths to the fixture derivations.
      drv = (mkHomebrewCask (args // overrides)).macosPackage.overrideAttrs (_: {
        allowedReferences = null;
      });
      expectedBuilderLogEntries = [ message ];
    };
  armInput = path: {
    inputs = args.inputs // {
      arm64 = path;
    };
  };
in
pkgs.linkFarm "macho-tests" {
  graph = check sample;
  unapproved = reject "Unapproved library" { privateLibraries = [ "libparent.dylib" ]; };
  wrongCPU = reject "Expected a thin arm64" (armInput "${intel}/sample");
  wrongOS = reject "Expected one macOS build target" (armInput "${arm}/ios");
  wrongID = reject "Library ID" (
    armInput "${arm}/mismatch" // { privateLibraries = [ "libwrong.dylib" ]; }
  );
  alreadyUniversal = reject "Expected a thin 64-bit" (armInput "${sample.macosPackage}/bin/sample");
  floor = reject "requires macOS" { minimumMacOS = 13; };
  minor = reject "requires macOS" (armInput "${arm}/newer");
  runpath = reject "Unsupported LC_RPATH" (armInput "${arm}/rpath");
  leftover = reject "Unresolved Nix store reference" (armInput "${arm}/leftover");
}
