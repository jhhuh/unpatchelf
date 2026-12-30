use elf.nu *

# The last hyphen preceding a digit is the default version boundary.
export def parse-store-path [store_path: string] {
    let base = $store_path | path basename | str replace -r '^[a-z0-9]{32}-' ''
    let parsed = $base | parse -r '^(?<name>.+)-(?<version>[0-9].*)$'
    if ($parsed | is-empty) { {name: $base, version: "0"} } else { $parsed | first }
}

export def get-closure [store_path: string] {
    let result = ^nix-store -qR $store_path | complete
    if $result.exit_code != 0 { error make $"Cannot query closure for ($store_path) — ($result.stderr)" }
    $result.stdout | lines | sort
}

# Include hidden files. Never descend into symlinks or read special files.
export def regular-files [root: string] {
    let files = ^find $root -type f -print0 | complete
    if $files.exit_code != 0 { error make $"Cannot scan ($root) — ($files.stderr)" }
    $files.stdout | split row (char nul) | where {|file| $file != "" } | sort
}

export def find-elf-files [root: string] {
    regular-files $root | where {|file| is-elf $file }
}

export def provided-sonames [root: string] {
    find-elf-files $root | each {|file|
        let tags = read-elf $file "-d" | parse-elf-dynamic
        if $tags.soname != null {
            $tags.soname
        } else if ($file | path basename) =~ '\.so(\.|$)' {
            $file | path basename
        }
    } | uniq | sort
}

# Search bytes, including files with NULs or non-UTF8 text. grep status 1
# means no matches, while any higher status indicates a read error.
export def file-store-refs [file: string] {
    let matches = with-env {LC_ALL: C} {
        ^grep -aEo '/nix/store/[a-zA-Z0-9+._?=-]*' -- $file | complete
    }
    if $matches.exit_code > 1 { error make $"Cannot inspect ($file) — ($matches.stderr)" }
    $matches.stdout | lines | uniq
}

export def find-nix-store-refs [root: string] {
    regular-files $root | where {|file| not (is-elf $file) } | each {|file|
        let refs = file-store-refs $file
        if ($refs | is-not-empty) { {file: ($file | path relative-to $root), refs: $refs} }
    }
}
