# Analyze phase — single binary (Mode 1) and full derivation (Mode 2)

use elf.nu *
use arch.nu *
use nix-closure.nu *

# Mode 1: analyze a single ELF binary
export def analyze-binary [path: string] {
    if not (is-elf $path) {
        error make { msg: $"($path) is not an ELF file" }
    }

    let info = analyze-elf $path
    let arch = readelf-machine-to-arch $info.machine

    {
        arch: $arch
        binaries: [{
            path: ($path | path basename)
            interpreter: $info.interp
            needed: $info.needed
            rpath: $info.rpath
            glibc_version_needed: $info.glibc_version_needed
            other_version_reqs: $info.other_version_reqs
        }]
    }
}

# Mode 2: analyze a full Nix derivation
export def analyze-derivation [store_path: string, --name: string, --version: string] {
    let parsed = parse-store-path $store_path
    let pkg_name = if ($name | is-empty) { $parsed.name } else { $name }
    let pkg_version = if ($version | is-empty) { $parsed.version } else { $version }

    # Find and analyze all ELF files in the top-level package
    let elf_files = find-elf-files $store_path
    mut arch = ""
    mut binaries = []

    for f in $elf_files {
        let info = try {
            analyze-elf $f
        } catch {
            # Skip files where analyze-elf fails (e.g. .so without interpreter)
            null
        }
        if $info == null { continue }

        let file_arch = readelf-machine-to-arch $info.machine
        if ($arch | is-empty) { $arch = $file_arch }

        let rel = $f | str replace $"($store_path)/" ""
        $binaries = ($binaries | append [{
            path: $rel
            interpreter: $info.interp
            needed: $info.needed
            rpath: $info.rpath
            glibc_version_needed: $info.glibc_version_needed
            other_version_reqs: $info.other_version_reqs
        }])
    }

    # Get closure and scan each dep for DT_SONAME
    let closure_paths = get-closure $store_path
        | where { |p| $p != $store_path }

    let closure = $closure_paths | each { |dep|
        let dep_elfs = try { find-elf-files $dep } catch { [] }
        let provides = $dep_elfs | each { |ef|
            let dyn_out = ^readelf -d $ef | complete | get stdout
            let parsed_dyn = $dyn_out | parse-elf-dynamic
            $parsed_dyn.soname
        } | where { |s| $s != null }
        { store_path: $dep, provides: $provides }
    }

    # Scan for nix store refs in non-ELF files
    let nix_store_refs = find-nix-store-refs $store_path

    {
        package: { name: $pkg_name, version: $pkg_version, store_path: $store_path }
        arch: $arch
        binaries: $binaries
        closure: $closure
        nix_store_refs: $nix_store_refs
    }
}
