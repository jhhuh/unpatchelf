use arch.nu *
use contents.nu *

# Compare semver-style version strings. Return true if a > b.
export def version-gt [a: string, b: string]: nothing -> bool {
    let a_parts = ($a | split row "." | each { |p| $p | into int })
    let b_parts = ($b | split row "." | each { |p| $p | into int })
    let len = ([($a_parts | length) ($b_parts | length)] | math max)
    mut i = 0
    while $i < $len {
        let av = if $i < ($a_parts | length) { $a_parts | get $i } else { 0 }
        let bv = if $i < ($b_parts | length) { $b_parts | get $i } else { 0 }
        if $av > $bv { return true }
        if $av < $bv { return false }
        $i = $i + 1
    }
    false
}

# Resolve a manifest against a Debian target release
export def resolve-manifest [
    manifest: record,
    contents: table,
    packages: list<record>,
    target: string,
    --ignore-nix-refs
]: nothing -> record {
    let arch = $manifest.arch
    let multiarch = (multiarch-tuple $arch)
    let interp = (interpreter-path $arch)

    # Check nix store refs (top-level manifest field from analyze-derivation)
    if not $ignore_nix_refs {
        let nix_refs = ($manifest | get -o nix_store_refs | default [])
        if ($nix_refs | is-not-empty) {
            let files = ($nix_refs | each { |r| $r.file } | str join ", ")
            error make {msg: $"Non-ELF files contain /nix/store/ references: ($files). Use --ignore-nix-refs to override."}
        }
    }

    # Get target glibc version (major.minor from version like "2.36-9+deb12u9")
    let libc6_version_full = (get-package-version $packages "libc6")
    let target_glibc = ($libc6_version_full | parse --regex '(?P<major>\d+)\.(?P<minor>\d+)' | first | $"($in.major).($in.minor)")

    # Check each binary's glibc_version_needed against target
    for b in $manifest.binaries {
        let needed = ($b | get -o glibc_version_needed | default null)
        if $needed != null {
            if (version-gt $needed $target_glibc) {
                error make {msg: $"binary ($b.path) needs glibc ($needed) but target ($target) only has ($target_glibc)"}
            }
        }
    }

    # Collect all needed sonames and look up packages
    let all_sonames = ($manifest.binaries | each { |b| $b | get -o needed | default [] } | flatten | uniq)
    let dep_packages = ($all_sonames | each { |s| lookup-soname $contents $s $multiarch } | uniq)

    # Build depends list — libc6 with version constraint first, then others
    let max_glibc_needed = ($manifest.binaries | each { |b| $b | get -o glibc_version_needed | default "0" } | sort | last)
    let libc6_dep = (["libc6 (>= " $max_glibc_needed ")"] | str join)
    let other_deps = ($dep_packages | where { |p| $p != "libc6" })
    let depends = ([$libc6_dep] | append $other_deps)

    # Build closure_mapping from manifest.closure if available
    let closure = ($manifest | get -o closure | default [])
    let closure_mapping = ($closure | each { |c|
        let dep_pkgs = ($c.provides | each { |soname|
            try { lookup-soname $contents $soname $multiarch } catch { null }
        } | where { |p| $p != null } | uniq)
        if ($dep_pkgs | is-empty) { null } else {
            {nix: $c.store_path, deb: ($dep_pkgs | first)}
        }
    } | where { |m| $m != null })

    let resolution = {
        target: $target,
        target_glibc_version: $target_glibc,
        interpreter: $interp,
        rpath: [$"/usr/lib/($multiarch)" "/usr/lib"],
        depends: $depends,
        closure_mapping: $closure_mapping,
    }

    $manifest | merge {resolution: $resolution}
}
