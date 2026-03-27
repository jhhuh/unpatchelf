# Parse a Nix store path into {name, version}.
# Convention: /nix/store/<32-char-hash>-<name>-<version>
# Split on last hyphen-followed-by-digit boundary.
export def parse-store-path [store_path: string] {
    # Strip the /nix/store/<hash>- prefix
    let basename = ($store_path | path basename)
    # The hash is always 32 chars followed by a hyphen
    let name_ver = ($basename | str substring 33..)

    # Find the first hyphen followed by a digit
    let chars = ($name_ver | split chars)
    let len = ($chars | length)
    mut split_idx = -1
    mut i = 1
    while $i < $len {
        if ($chars | get ($i - 1)) == "-" and ($chars | get $i) =~ '^\d$' {
            $split_idx = ($i - 1)
            break
        }
        $i = $i + 1
    }

    if $split_idx == -1 {
        # No version found
        {name: $name_ver, version: "0"}
    } else {
        let name = ($name_ver | str substring 0..($split_idx - 1))
        let version = ($name_ver | str substring ($split_idx + 1)..)
        {name: $name, version: $version}
    }
}

# Run `nix-store -qR` and return list of store paths.
export def get-closure [store_path: string] {
    nix-store -qR $store_path | lines
}

# Find all ELF files (by magic bytes) under a store path.
export def find-elf-files [store_path: string] {
    let elf_magic = (0x[7f 45 4c 46])  # \x7fELF
    glob $"($store_path)/**/*"
    | where { |f|
        try {
            let info = (ls -l $f | first)
            if $info.type != "file" { return false }
            let header = (open $f --raw | bytes at 0..3)
            $header == $elf_magic
        } catch {
            false
        }
    }
}

# Find non-ELF files containing /nix/store/ references.
# Returns [{file: relative_path, refs: [store_paths]}]
export def find-nix-store-refs [store_path: string] {
    let elf_magic = (0x[7f 45 4c 46])
    glob $"($store_path)/**/*"
    | where { |f|
        try {
            let info = (ls -l $f | first)
            $info.type == "file"
        } catch {
            false
        }
    }
    | where { |f|
        try {
            let header = (open $f --raw | bytes at 0..4)
            $header != $elf_magic
        } catch {
            true  # if we can't read header, it's not ELF
        }
    }
    | each { |f|
        try {
            let content = (open $f --raw | decode utf-8)
            let refs = ($content
                | parse --regex '/nix/store/[a-z0-9]{32}-[^\s\0"''\\)]+'
                | get capture0
                | uniq)
            if ($refs | is-empty) {
                null
            } else {
                let rel = ($f | str replace $"($store_path)/" "")
                {file: $rel, refs: $refs}
            }
        } catch {
            null
        }
    }
    | where { |r| $r != null }
}
