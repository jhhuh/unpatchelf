use arch.nu *
use library.nu select-library

# A nullable key still has to be present. Distinguish an absent property
# from a null SONAME, interpreter or glibc requirement.
def require [value: any, fields: record, context: string] {
    if ($value | describe -d).type != record { error make $"Expected a record at ($context)" }
    for field in ($fields | transpose key kind) {
        let key = $field.key
        if $key not-in $value { error make $"Missing manifest field ($context).($key)" }
        let item = $value | get $key
        let valid = match $field.kind {
            strings => { ($item | describe -d).type == list and ($item | all {|s| ($s | describe) == string }) }
            nullable => { $item == null or ($item | describe) == string }
            string => { ($item | describe) == string and ($item | is-not-empty) }
            _ => { ($item | describe -d).type == $field.kind }
        }
        if not $valid { error make $"Invalid manifest field ($context).($key), expected ($field.kind)" }
    }
}

export def validate-manifest [manifest: record, --resolved] {
    if $manifest.schema_version? != 1 or ($manifest.schema_version | describe) != int {
        error make "Missing or unsupported schema_version. Run analyze again to generate version 1."
    }
    require $manifest {arch: string, binaries: list} manifest
    deb-arch $manifest.arch | ignore
    if ($manifest.binaries | is-empty) { error make "Empty payload. Expected at least one ELF in binaries." }
    let directory = "package" in $manifest
    if $directory {
        require $manifest.package {name: string, version: string, store_path: string} package
        if not ($manifest.package.store_path | str starts-with "/") { error make "Expected absolute package.store_path" }
        require $manifest {closure: list, nix_store_refs: list} manifest
        for dep in $manifest.closure { require $dep {store_path: string, provides: strings} closure }
        for ref in $manifest.nix_store_refs { require $ref {file: string, refs: strings} nix_store_refs }
    } else if ($manifest.binaries | length) != 1 {
        error make "A single-file manifest must have exactly one binary"
    }
    for b in $manifest.binaries {
        require $b {
            path: string, source: string, elf_type: string, interpreter: nullable, soname: nullable,
            needed: strings, rpath: strings, glibc_version_needed: nullable, other_version_reqs: strings
        } binaries
        if $b.path =~ '(^/|//|/$|(^|/)\.{1,2}(/|$))' or not ($b.source | str starts-with "/") {
            error make "Expected a safe relative binaries.path and absolute binaries.source"
        }
        if $directory {
            if ($manifest.package.store_path | path join $b.path) != $b.source {
                error make $"Inconsistent source for ($b.path) under package.store_path"
            }
        } else if ($b.path | path basename) != $b.path { error make "Expected a single filename in binaries.path" }
        if $b.elf_type not-in [DYN EXEC] { error make $"Invalid ELF type for ($b.path)" }
        if $b.glibc_version_needed != null and $b.glibc_version_needed !~ '^[0-9]+(\.[0-9]+)+$' {
            error make $"Invalid glibc_version_needed for ($b.path)"
        }
    }
    if $resolved {
        require $manifest {resolution: record} manifest
        let r = $manifest.resolution
        require $r {
            target: string, target_glibc_version: string, interpreter: string,
            rpath: strings, depends: strings, closure_mapping: list
        } resolution
        for mapping in $r.closure_mapping { require $mapping {nix: string, deb: string} closure_mapping }
        if 'library' in $r {
            require $r {library: string} resolution
            if $r.library != (select-library $manifest).binary.path {
                error make "Invalid resolution.library. Resolve the library again."
            }
        }
        if $r.interpreter != (interpreter-path $manifest.arch) or (($r.rpath | is-empty) != ('library' in $r)) {
            error make "Invalid resolution paths. Run resolve again."
        }
    }
}

export def read-manifest [file: string] {
    let data = open --raw $file | from json
    if ($data | describe -d).type != record { error make "Expected a JSON manifest object" }
    $data
}
