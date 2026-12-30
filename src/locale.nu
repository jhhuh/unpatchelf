use elf.nu read-elf

# Only relocate the catalog directory if the package actually supplies
# translations. Do not follow links while deciding what the payload owns.
export def has-catalogs [root: string] {
    let locales = $root | path join usr/share/locale
    if ($locales | path type) != dir { return false }
    let found = ^find $locales -mindepth 3 -maxdepth 3 -type f -path '*/LC_MESSAGES/*.mo' -size +0c -print -quit | complete
    if $found.exit_code != 0 { error make $"Cannot inspect ($locales) — ($found.stderr)" }
    $found.stdout | is-not-empty
}

# Only accept a complete C string within the one allocated, read-only
# .rodata section. Offsets here are file offsets after patchelf has run.
def catalog-offsets [file: string, original: string] {
    let hits = ^grep -aobF -- $original $file | complete
    if $hits.exit_code == 1 { return [] }
    if $hits.exit_code != 0 { error make $"Cannot search ($file) — ($hits.stderr)" }
    let elf = read-elf $file "-S" "--dyn-syms"
    if $elf !~ '(?m)\bFUNC\s+(GLOBAL|WEAK)\s+DEFAULT\s+UND\s+bindtextdomain(@\S+)?(\s|$)' { return [] }
    let section = $elf | parse -r '(?m)^\s*\[\s*\d+\]\s+\.rodata\s+PROGBITS\s+\S+\s+(?<offset>\w+)\s+(?<size>\w+)\s+\S+\s+A\s+'
    if ($section | length) != 1 { return [] }
    let start = $section.0.offset | into int --radix 16
    let end = $start + ($section.0.size | into int --radix 16)
    let needle = $original | into binary | bytes add --end 0x[00]
    $hits.stdout | lines | each {|line|
        let offset = $line | split row ":" | first | into int
        let last = $offset + ($needle | bytes length) - 1
        if $offset >= $start and $last < $end {
            let first = if $offset == $start { $start } else { $offset - 1 }
            let expected = if $offset == $start { $needle } else { $needle | bytes add 0x[00] }
            if (open --raw $file | bytes at ($first..$last)) == $expected { $offset }
        }
    }
}

export def relocate-catalogs [file: string, base: string] {
    if $base !~ '^/nix/store/[a-z0-9]{32}-[^/]+$' { return }
    let original = $base | path join share/locale
    # The new terminator lands inside the old store hash. Touch only this
    # prefix, leaving file size and potentially shared suffix strings intact.
    let replacement = "/usr/share/locale" | into binary | bytes add --end 0x[00]
    for offset in (catalog-offsets $file $original) {
        let result = $replacement | ^dd $"of=($file)" bs=1 $"seek=($offset)" conv=notrunc status=none | complete
        if $result.exit_code != 0 { error make $"Cannot relocate catalog path in ($file) — ($result.stderr)" }
    }
}
