use elf.nu *
use arch.nu *
use nix-closure.nu *

def inspect [source: string, path: string] {
    let info = analyze-elf $source
    let arch = readelf-machine-to-arch $info.machine
    {arch: $arch, binary: ($info | reject machine | merge {source: $source, path: $path})}
}

export def analyze-binary [path: string] {
    let file = inspect ($path | path expand --strict) ($path | path basename)
    {schema_version: 1, arch: $file.arch, binaries: [$file.binary]}
}

export def analyze-derivation [store_path: string, --name: string, --version: string] {
    let root = $store_path | path expand --strict
    let parsed = parse-store-path $root
    let files = find-elf-files $root | each {|file| inspect $file ($file | path relative-to $root) }
    if ($files | is-empty) { error make $"No ELF files found in ($root)" }
    let arches = $files.arch | uniq
    if ($arches | length) != 1 { error make $"Mixed architectures in ($root) — ($arches | str join ', ')" }

    let closure = if $root =~ '^/nix/store/[^/]+$' {
        get-closure $root | where {|dep| $dep != $root } | each {|dep|
            {store_path: $dep, provides: (provided-sonames $dep)}
        }
    } else { [] }
    {
        schema_version: 1
        package: {name: ($name | default $parsed.name), version: ($version | default $parsed.version), store_path: $root}
        arch: $arches.0
        binaries: $files.binary
        closure: $closure
        nix_store_refs: (find-nix-store-refs $root)
    }
}

export def analyze-input [path: string, --name: string, --version: string] {
    match ($path | path expand | path type) {
        file => { analyze-binary $path }
        dir => { analyze-derivation $path --name $name --version $version }
        _ => { error make $"Missing or unsupported input '($path)'. Supply an ELF file or output directory." }
    }
}
