# ELF parsing module — wraps readelf output into structured data

# Check if a file is an ELF binary by reading magic bytes
export def is-elf [path: string]: nothing -> bool {
    let magic = open $path --raw | bytes at 0..3
    $magic == (0x[7f 45 4c 46])
}

# Parse `readelf -h` output, extract machine field
export def parse-elf-headers []: string -> record {
    let input = $in
    let machine = $input
        | lines
        | where {|line| $line | str contains "Machine:"}
        | first
        | parse --regex '^\s*Machine:\s+(?P<machine>.+)$'
        | get machine
        | first
        | str trim
    { machine: $machine }
}

# Parse `readelf -d` output, extract needed libs, rpath/runpath, soname
export def parse-elf-dynamic []: string -> record {
    let input = $in

    let needed = $input
        | lines
        | where {|line| $line | str contains "(NEEDED)"}
        | each {|line|
            $line
            | parse --regex '\[(?P<lib>[^\]]+)\]'
            | get lib
            | first
        }

    let rpath_lines = $input
        | lines
        | where {|line| ($line | str contains "(RPATH)") or ($line | str contains "(RUNPATH)")}

    let rpath = if ($rpath_lines | is-empty) {
        []
    } else {
        let matched = $rpath_lines
            | first
            | parse --regex '\[(?P<paths>[^\]]+)\]'
        if ($matched | is-empty) {
            []
        } else {
            $matched | get paths | first | split row ":"
        }
    }

    let soname_lines = $input
        | lines
        | where {|line| $line | str contains "(SONAME)"}

    let soname = if ($soname_lines | is-empty) {
        null
    } else {
        $soname_lines
        | first
        | parse --regex '\[(?P<name>[^\]]+)\]'
        | get name
        | first
    }

    { needed: $needed, rpath: $rpath, soname: $soname }
}

# Parse `readelf -l` output, extract interpreter path
export def parse-elf-interp []: string -> string {
    $in
    | lines
    | where {|line| $line | str contains "Requesting program interpreter:"}
    | first
    | parse --regex 'Requesting program interpreter:\s*(?P<interp>[^\]]+)\]'
    | get interp
    | first
    | str trim
}

# Parse `readelf -V` output, extract max GLIBC version needed and other version reqs
export def parse-elf-verneed []: string -> record {
    let input = $in

    # Find the "Version needs section" block
    let verneed_lines = $input
        | lines
        | skip while {|line| not ($line | str starts-with "Version needs section")}

    # Parse File: entries and their Name: children
    let file_blocks = $verneed_lines
        | where {|line| ($line | str contains "File:") or ($line | str contains "Name:")}

    mut current_file = ""
    mut glibc_versions = []
    mut other_reqs = []

    for line in $file_blocks {
        if ($line | str contains "File:") {
            $current_file = ($line | parse --regex 'File:\s+(?P<file>\S+)' | get file | first)
        } else if ($line | str contains "Name:") {
            let name = $line | parse --regex 'Name:\s+(?P<name>\S+)' | get name | first
            if ($name | str starts-with "GLIBC_") {
                $glibc_versions = ($glibc_versions | append $name)
            } else {
                $other_reqs = ($other_reqs | append $name)
            }
        }
    }

    # Find max GLIBC version by comparing version strings
    let glibc_version_needed = if ($glibc_versions | is-empty) {
        null
    } else {
        # Strip GLIBC_ prefix, split into parts, sort, take max
        $glibc_versions
        | each {|v| $v | str replace "GLIBC_" ""}
        | sort --natural
        | last
    }

    { glibc_version_needed: $glibc_version_needed, other_version_reqs: $other_reqs }
}

# Run all readelf commands on a file and return combined info
export def analyze-elf [path: string]: nothing -> record {
    if not (is-elf $path) {
        error make { msg: $"($path) is not an ELF file" }
    }

    let headers = run-external "readelf" "-h" $path | complete | get stdout | parse-elf-headers
    let dynamic = run-external "readelf" "-d" $path | complete | get stdout | parse-elf-dynamic
    let interp = run-external "readelf" "-l" $path | complete | get stdout | parse-elf-interp
    let verneed = run-external "readelf" "-V" $path | complete | get stdout | parse-elf-verneed

    {
        machine: $headers.machine
        needed: $dynamic.needed
        rpath: $dynamic.rpath
        soname: $dynamic.soname
        interp: $interp
        glibc_version_needed: $verneed.glibc_version_needed
        other_version_reqs: $verneed.other_version_reqs
    }
}
