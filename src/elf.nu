use versions.nu max-version

export def is-elf [path: string]: nothing -> bool {
    (open --raw $path | bytes at 0..3) == 0x[7f 45 4c 46]
}

export def parse-elf-headers []: string -> record {
    let input = $in
    let machine = $input | parse -r '(?m)^\s*Machine:\s+(?<machine>[^\n]+)' | get machine | first | str trim
    let type = $input | parse -r '(?m)^\s*Type:\s+(?<type>\w+)' | get type | first
    if $input !~ 'Class:\s+ELF64' or $input !~ 'Data:.*little endian' or $type not-in [EXEC DYN] {
        error make $"Unsupported ELF header for ($machine). Expected a little-endian ELF64 executable or shared object."
    }
    {machine: $machine, elf_type: $type}
}

export def parse-elf-dynamic []: string -> record {
    let tags = $in | lines
        | where {|line| $line =~ '\((NEEDED|RPATH|RUNPATH|SONAME)\)' }
        | each {|line|
            $line | parse -r '\((?<tag>\w+)\).*?\[(?<value>.*)\]' | first
        }
    let needed = $tags | where tag == NEEDED | each { get value }
    let rpath = $tags | where {|row| $row.tag in [RPATH RUNPATH] }
        | each { get value | split row ':' } | flatten
    let soname = $tags | where tag == SONAME | get -o 0.value
    {needed: $needed, rpath: $rpath, soname: $soname}
}

export def parse-elf-interp [] {
    let input = $in
    if $input !~ '(?m)^\s*INTERP\s' and $input !~ 'Requesting program interpreter:' { return null }
    $input | parse -r 'Requesting program interpreter:\s*(?<interp>[^\]]+)\]' | first | get interp
}

export def parse-elf-verneed []: string -> record {
    let names = $in | lines
        | skip while {|line| not ($line | str starts-with "Version needs section") }
        | take while {|line| not ($line | str starts-with "Version definition section") }
        | where {|line| $line =~ 'Name:' }
        | each { parse -r 'Name:\s+(?<name>\S+)' | first | get name }
    let numeric = '^GLIBC_[0-9]+(\.[0-9]+)+$'
    let required = $names | where {|name| $name =~ $numeric }
        | each { str replace 'GLIBC_' '' } | max-version
    {glibc_version_needed: $required, other_version_reqs: ($names | where {|name| $name !~ $numeric })}
}

# Read once, in a fixed locale. readelf can report corrupt tables on stderr
# even when it returns a successful status.
export def read-elf [path: string, ...flags: string] {
    let result = with-env {LC_ALL: C} { ^readelf -W ...$flags -- $path | complete }
    if $result.exit_code != 0 or ($result.stderr | is-not-empty) {
        error make $"readelf failed on ($path) — ($result.stderr | str trim)"
    }
    $result.stdout
}

export def analyze-elf [path: string]: nothing -> record {
    if not (is-elf $path) { error make $"($path) is not an ELF file" }
    let output = read-elf $path "-h" "-d" "-l" "-V"
    try {
        $output | parse-elf-headers
            | merge ($output | parse-elf-dynamic)
            | merge ($output | parse-elf-verneed)
            | insert interpreter ($output | parse-elf-interp)
    } catch {|err|
        error make {msg: $"Cannot parse ELF ($path)", inner: [$err]}
    }
}
