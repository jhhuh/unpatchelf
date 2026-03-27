# Parse a Debian Contents file into a table of {path, package}
export def parse-contents []: string -> table {
    $in | lines | skip 1 | where { |line| ($line | str trim) != "" } | each { |line|
        let parts = ($line | parse --regex '(?P<path>\S+)\s+(?P<package>\S+)$')
        $parts | first
    }
}

# Look up a soname in the parsed Contents table by basename, preferring multiarch dir
export def lookup-soname [index: table, soname: string, multiarch: string]: nothing -> string {
    let matches = ($index | where { |row| ($row.path | path basename) == $soname })
    if ($matches | is-empty) {
        error make {msg: $"soname not found: ($soname)"}
    }
    let preferred = ($matches | where { |row| $row.path | str contains $multiarch })
    if ($preferred | is-empty) {
        $matches | first | get package
    } else {
        $preferred | first | get package
    }
}

# Parse a Debian Packages index into list of {package, version}
export def parse-packages []: string -> list<record> {
    $in | split row "\n\n" | where { |block| ($block | str trim) != "" } | each { |block|
        let pkg = ($block | lines | where { |l| $l | str starts-with "Package:" } | first | split column ":" --number 2 | get column1 | first | str trim)
        let ver = ($block | lines | where { |l| $l | str starts-with "Version:" } | first | split column ":" --number 2 | get column1 | first | str trim)
        {package: $pkg, version: $ver}
    }
}

# Get version of a specific package from parsed packages list
export def get-package-version [packages: list<record>, name: string]: nothing -> string {
    let matches = ($packages | where { |row| $row.package == $name })
    if ($matches | is-empty) {
        error make {msg: $"package not found: ($name)"}
    }
    $matches | first | get version
}

# Download and cache Contents and Packages index files
export def fetch-indexes [
    target: string,
    deb_arch: string,
    --mirror: string = "http://deb.debian.org/debian",
    --refresh
]: nothing -> record {
    let cache_dir = ($"~/.cache/unpatchelf/($target)" | path expand)
    mkdir $cache_dir

    let contents_file = ($cache_dir | path join $"Contents-($deb_arch).gz")
    let packages_file = ($cache_dir | path join "Packages.gz")

    let max_age = 7 * 24 * 60 * 60 * 1_000_000_000  # 7 days in nanoseconds

    for item in [
        {url: $"($mirror)/dists/($target)/main/Contents-($deb_arch).gz", file: $contents_file}
        {url: $"($mirror)/dists/($target)/main/binary-($deb_arch)/Packages.gz", file: $packages_file}
    ] {
        let needs_download = if $refresh {
            true
        } else if not ($item.file | path exists) {
            true
        } else {
            let age = (date now) - ($item.file | ls $in | first | get modified)
            $age > ($max_age | into duration)
        }

        if $needs_download {
            print $"Downloading ($item.url)..."
            http get $item.url | save --force $item.file
        }
    }

    {contents_file: $contents_file, packages_file: $packages_file}
}
