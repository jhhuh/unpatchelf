# Contents rows can have spaces in the path and a comma-separated list of
# section-qualified providers. Modern mirrors often omit the header.
export def parse-contents []: string -> list<record> {
    $in | lines | parse -r '^(?<path>.*\S)\s+(?<providers>\S+)\s*$'
        | where providers != LOCATION
        | each {|row|
            $row.providers | split row ',' | each {|provider|
                {path: $row.path, package: ($provider | path basename)}
            }
        } | flatten
}

export def lookup-soname [index: list<record>, soname: string, multiarch: string] {
    let dirs = [$"usr/lib/($multiarch)" $"lib/($multiarch)" usr/lib lib]
    let matches = $index | where {|row|
        ($row.path | path basename) == $soname and ($row.path | path dirname) in $dirs
    }
    if ($matches | is-empty) {
        error make $"Unresolved SONAME ($soname) for ($multiarch). Check the target and mirror or provide the library in the output."
    }
    $matches | insert rank {|row| $dirs | enumerate | where item == ($row.path | path dirname) | first | get index }
        | sort-by rank package | first | get package
}

export def parse-packages []: string -> list<record> {
    $in | str replace --all "\r\n" "\n" | split row "\n\n"
        | where {|block| ($block | str trim) != "" }
        | each {|block|
            let name = $block | parse -r '(?m)^Package:[ \t]+(?<name>\S+)' | first | get name
            let version = $block | parse -r '(?m)^Version:[ \t]+(?<version>\S+)' | first | get version
            {package: $name, version: $version}
        }
}

export def get-package-version [packages: list<record>, name: string] {
    let rows = $packages | where package == $name
    if ($rows | is-empty) { error make $"Package ($name) missing from Packages.gz. Check the mirror or use --refresh." }
    $rows.0.version
}

# Keep the multi-million-line Contents index outside the Nushell process.
# Values in ENVIRON are data, never regular expressions or awk source.
export def load-indexes [indexes: record, sonames: list<string>] {
    let contents = with-env {LC_ALL: C, WANTED: ($sonames | str join "\n")} {
        ^gzip -dc -- $indexes.contents_file
            | ^awk 'BEGIN { n=split(ENVIRON["WANTED"], a, "\n"); for (i=1;i<=n;i++) wanted[a[i]]=1 }
                /^(usr\/)?lib\// { name=$1; sub(/^.*\//, "", name); if (name in wanted) print }'
            | collect | parse-contents
    }
    let candidates = $contents | each { get package } | append libc6 | uniq
    let packages = with-env {LC_ALL: C, WANTED: ($candidates | str join "\n")} {
        ^gzip -dc -- $indexes.packages_file
            | ^awk 'BEGIN { n=split(ENVIRON["WANTED"], a, "\n"); for (i=1;i<=n;i++) wanted[a[i]]=1 }
                /^Package: / { keep=($2 in wanted) }
                keep && /^(Package|Version): / { print }
                /^$/ { if (keep) print ""; keep=0 }'
            | collect | parse-packages
    }
    let available = $packages | each { get package }
    {contents: ($contents | where {|row| $row.package in $available }), packages: $packages}
}

export def fetch-indexes [
    target: string, deb_arch: string,
    --mirror: string = "https://deb.debian.org/debian",
    --refresh
] {
    if $target !~ '^[a-z0-9][a-z0-9.-]*$' or $deb_arch not-in [amd64 arm64] {
        error make $"Invalid Debian target ($target)/($deb_arch)"
    }
    let base = $mirror | str trim --right --char '/'
    let cache = $env.XDG_CACHE_HOME? | default ($env.HOME | path join .cache)
    let parent = $cache | path join unpatchelf ($base | hash sha256) $target | path expand
    let dir = $parent | path join $deb_arch
    let indexes = {contents_file: ($dir | path join Contents.gz), packages_file: ($dir | path join Packages.gz)}
    if not $refresh and ([$indexes.contents_file $indexes.packages_file] | all {|file|
        ($file | path type) == file and ((date now) - (ls -D $file | first | get modified)) < 7day
    }) { return $indexes }

    mkdir $parent
    let tmp = mktemp -d -p $parent 'download.XXXXXXXX'
    try {
        let url = $"($base)/dists/($target)/main"
        for entry in [
            {path: $"Contents-($deb_arch).gz", dest: Contents.gz}
            {path: $"binary-($deb_arch)/Packages.gz", dest: Packages.gz}
        ] {
            let file = $tmp | path join $entry.dest
            print --stderr $"Downloading ($url)/($entry.path)"
            ^curl -fsSL --retry 2 --proto '=https,http,file' --output $file -- $"($url)/($entry.path)"
            ^gzip -t -- $file
        }
        # Publish both verified files together on the cache filesystem.
        if ($dir | path exists) {
            ^mv --exchange --no-copy -T -- $tmp $dir
        } else {
            ^mv -T -- $tmp $dir
        }
    } catch {|err|
        rm -rf $tmp
        error make {msg: $"Could not refresh ($target)/($deb_arch) indexes from ($base)", inner: [$err]}
    }
    rm -rf $tmp
    $indexes
}
